import Foundation
import JourneyCore

extension ArchiveStore {
    /// After a decision about some photos' location, works out again only the moves into and out of
    /// those photos; every other saved road stays. A photo without a capture time is not on the route.
    /// Queued with the other edits made while route work runs, so they are worked out in one pass after it.
    func recalculateRoutes(of photoIDs: Set<UUID>) {
        guard let workspace = tripWorkspace, !workspace.isHistorical, selectedTripID == workspace.revision.trip.id,
              let days = try? recallDays(for: workspace) else { return }
        let routed = Set(workspace.photos.filter { photo in
            photoIDs.contains(photo.id) && photo.time.map { time in days.contains { $0.contains(time) } } == true
        }.map(\.id))
        guard !routed.isEmpty else { return }
        recalculateSoon(photos: routed, tripID: workspace.revision.trip.id)
    }

    /// The trip screen's map arrangement: "overview" (전체 지도), "day" (하루 지도) or "both" (함께 보기).
    /// Kept in the app's defaults, which the trip screen and the 보기 menu both read.
    static let recallMapModeKey = "recall.workspace.mapMode"
    static let recallOverviewVisibleKey = "recall.overview.visible"
    /// The arrangement in force; before any choice, the one the older 전체 지도 switch chose.
    static func recallMapMode(raw: String, showsOverview: Bool) -> String {
        raw.isEmpty ? (showsOverview ? "overview" : "day") : raw
    }
    /// The arrangements in the order the trip screen and the 보기 menu list them.
    static let recallMapModes: [(tag: String, title: String)] = [("overview", String(localized: "전체 지도")), ("day", String(localized: "하루 지도")), ("both", String(localized: "함께 보기"))]

    /// Changes the map arrangement from the trip screen or the 보기 menu. Each map keeps showing the
    /// area it showed, at whatever size it now has. Choosing the arrangement in force changes nothing.
    func setRecallMapMode(_ mode: String, defaults: UserDefaults = .standard) {
        guard mode != currentRecallMapMode(defaults) else { return }
        inPlaceEdits.clear()
        // With the day map on screen the whole-trip map shows the whole trip, not a look the itinerary asked for.
        if mode != "overview" { recallOverviewPresentation.releaseHold() }
        keepRecallMapAreas()
        defaults.set(mode, forKey: Self.recallMapModeKey)
        defaults.set(mode != "day", forKey: Self.recallOverviewVisibleKey)
    }

    /// The trip screen is about to lay its maps out again: each keeps the area it shows.
    func keepRecallMapAreas() {
        recallOverviewPresentation.keepVisibleArea()
        recallDayPresentation.keepVisibleArea()
    }

    /// 보기 > 지도 전체 보기: the maps on screen frame the whole trip, and the day, again.
    func fitVisibleRecallMaps(defaults: UserDefaults = .standard) {
        let mode = currentRecallMapMode(defaults)
        if mode != "day" { recallOverviewPresentation.requestFit() }
        if mode != "overview" { recallDayPresentation.requestFit() }
    }

    /// The map arrangement in force now, read when the itinerary asks a map to look at something.
    var recallMapModeInForce: String { currentRecallMapMode(.standard) }

    private func currentRecallMapMode(_ defaults: UserDefaults) -> String {
        Self.recallMapMode(raw: defaults.string(forKey: Self.recallMapModeKey) ?? "",
            showsOverview: defaults.object(forKey: Self.recallOverviewVisibleKey) as? Bool ?? true)
    }

    /// Works out which map areas the open trip still lacks and what fetching them would take, for the
    /// owner to decide; nothing is sent to the public server yet. Areas the offline map holds are taken at
    /// once, since nothing leaves this Mac for them, and so are those the hosted road pack holds, which is
    /// fetched from without asking; the rest, and whatever the pack could not give after all, waits on the
    /// owner when the public server may be asked (`OpenStreetMapAreaSource.step`).
    /// `quietly`, as the offer after a route run, nothing is said when there is nothing to fetch, and while
    /// the offline map's drive is pending or refused nothing is asked of the pack's host either.
    func estimateMapData(quietly: Bool = false) {
        guard let session, let tripID = selectedTripID else { return }
        Task { @MainActor [weak self] in
            do {
                let source = await Self.mapDataSource().forEstimate(ownerAsked: !quietly)
                self?.noteStoreBlock(source.block)
                let estimate = try await session.openStreetMapFetchEstimate(tripID: tripID, source: source)
                guard let self, self.selectedTripID == tripID else { return }
                guard let estimate, estimate.areas > 0 else {
                    if !quietly {
                        self.status = estimate == nil ? String(localized: "경로 다시 찾기를 한 번 마치면 필요한 지도를 알 수 있습니다")
                            : String(localized: "이 여행에 필요한 지도는 모두 받아 두었습니다")
                    }
                    return
                }
                // The offer after a run waits for the trip screen, where it is asked.
                switch source.step(for: estimate, asks: !quietly || self.navigation == "trips", unprompted: quietly) {
                case .notConnected: if !quietly, source.block == nil { self.status = String(localized: "오프라인 지도가 연결되어 있지 않습니다") }
                case .notOffline: if !quietly { self.status = String(localized: "이 여행에 남은 지도는 오프라인 지도에 없습니다") }
                case .take(let thenAsk): self.takeMapData(publicServer: false, thenAsk: thenAsk, quietly: quietly)
                case .ask: self.mapDataEstimate = estimate
                case .wait: break
                }
            } catch {
                if !quietly { self?.reportOnStatusLine("필요한 지도를 알아보지 못했습니다", error) }
            }
        }
    }

    /// After a route run that left moves without a map: asks once per trip, while the app runs, whether
    /// to fetch the missing areas, with the same size the 여행 menu's 지도 받기… shows.
    func offerMapDataOnce(tripID: UUID) {
        guard selectedTripID == tripID, mapDataOfferedTripIDs.insert(tripID).inserted else { return }
        estimateMapData(quietly: true)
    }

    /// The trip's name for the status line, which shows on every screen.
    func tripTitle(_ tripID: UUID) -> String? {
        trips.first { $0.trip.id == tripID }?.trip.title
    }

    /// Where map areas come from now: the offline map chosen in Settings, the hosted road pack when fetching
    /// is on, and whether the public server may be asked. Nothing is asked of any host here.
    /// Opening the offline map reads a drive, so it is done off the main thread.
    /// A drive macOS has not answered about is waited on for a moment only (`OfflineStoreAccess`).
    nonisolated static func mapDataSource() async -> OpenStreetMapAreaSource {
        await OpenStreetMapAreaSource.currentWithin()
    }

    /// `mapDataSource`, saying on the status line once when the drive holding the offline map is not readable.
    /// While it is not, neither the public server nor the hosted pack is asked for a calculation the owner did
    /// not ask for by name (`ownerAsked`: 지도 받기): its hops are drawn unconfirmed and the next run finds the drive.
    func mapSource(ownerAsked: Bool = false) async -> OpenStreetMapAreaSource {
        let source = await Self.mapDataSource()
        noteStoreBlock(source.block)
        return ownerAsked ? source : source.holdingPublicServerWhileBlocked()
    }

    /// The one line for an offline store that cannot be read yet or was refused; the calculation goes on without it.
    func noteStoreBlock(_ block: OfflineStoreAccess.Block?) {
        guard let block, currentStatusFailure == nil else { return }
        let line = OfflineStoreAccess.line(block)
        if status != line { status = line }
    }

    /// The same line from work the owner did not start (idle readers): said only into an empty status line,
    /// and once per kind of block, so it never replaces what the owner's own action is reporting.
    /// A drive still pending also starts the asking again (`retryIdleReadersWhenDriveAnswers`).
    func noteIdleStoreBlock(_ block: OfflineStoreAccess.Block?) {
        guard let block else { return }
        if block == .pending { retryIdleReadersWhenDriveAnswers() }
        guard status.isEmpty, idleStoreBlockNoted != block else { return }
        idleStoreBlockNoted = block
        noteStoreBlock(block)
    }

    /// The idle readers that went on without the place store because the drive had not answered start again
    /// once it has: a few more asks a little later (the owner answering the macOS prompt, a drive spinning up),
    /// not only at the next time the trip is opened. One asking at a time; it ends when the drive answers.
    func retryIdleReadersWhenDriveAnswers() {
        guard idleStoreRetry == nil else { return }
        let probe = readPlaceStore
        idleStoreRetry = OfflineStoreAccess.whenAnswered(after: idleStoreRetryDelays, probe: probe) { [weak self] in
            await MainActor.run {
                self?.idleStoreRetry = nil
                self?.startBackgroundSceneReading()
            }
        }
    }

    /// Fetches every map area the open trip lacks, streets first, and keeps them: routes are then worked
    /// out from the library without waiting on the server. Areas the offline map holds come from it, and
    /// those the hosted pack holds from that.
    func downloadMapData() { takeMapData(publicServer: true) }

    /// Takes the open trip's missing areas: from the offline map and the hosted pack, and from the public
    /// server only with `publicServer` and when Settings allow it. With `thenAsk`, what is still missing
    /// afterwards is put to the owner: the areas neither holds and those the pack could not give now.
    /// `quietly`, as the offer after a route run, the run's own line stays on the status
    /// line; the areas taken are used by the next 경로 다시 찾기.
    private func takeMapData(publicServer: Bool, thenAsk: Bool = false, quietly: Bool = false) {
        mapDataEstimate = nil
        guard let session, let tripID = selectedTripID else { return }
        perform(activity: String(localized: "지도 준비 중…"), cancellable: true, blocksWindow: false, sparesJournals: true) {
            // 지도 받기… and the 받기 of its question are the owner's own asking; the offer after a run is not.
            let current = await self.mapSource(ownerAsked: publicServer || !quietly)
            var source = current
            source.allowsPublicServer = publicServer && current.allowsPublicServer
            // A drive that has not answered (or refused) has already said so on the status line.
            guard source.answersWithoutPublicServer || source.allowsPublicServer else {
                if current.block == nil { self.status = String(localized: "오프라인 지도가 연결되어 있지 않습니다") }
                return
            }
            let doing = source.store == nil ? String(localized: "지도 받는 중") : String(localized: "오프라인 지도에서 지도 꺼내는 중")
            self.activity = doing + "…"
            let fetched = try await session.fetchOpenStreetMapAreas(tripID: tripID, source: source) { done, total in
                Task { @MainActor in
                    self.progressIsDeterminate = total > 0
                    self.progress = total > 0 ? Double(done) / Double(total) : 0
                    self.activity = String(localized: "\(String(describing: doing)) · \(String(describing: done))/\(String(describing: total))곳")
                }
            }
            if quietly {
            } else if !source.allowsPublicServer, fetched.hosted > 0 || (source.store == nil && fetched.skipped > 0) {
                // Fetched from the hosted pack; what it could not give now is asked for again by the next run.
                self.status = fetched.skipped > 0 ? String(localized: "지도 \(String(describing: fetched.added))곳을 받았습니다 · \(String(describing: fetched.skipped))곳은 다음에 다시 받습니다")
                    : String(localized: "지도 \(String(describing: fetched.added))곳을 받아 두었습니다")
            } else if !source.allowsPublicServer {
                self.status = fetched.local > 0 ? String(localized: "지도 \(String(describing: fetched.local))곳을 오프라인 지도에서 꺼내 두었습니다")
                    : String(localized: "이 여행에 남은 지도는 오프라인 지도에 없습니다")
            } else if fetched.failed == 0, fetched.added > 0, fetched.local >= fetched.added {
                self.status = String(localized: "지도 \(String(describing: fetched.added))곳을 오프라인 지도에서 꺼내 두었습니다")
            } else {
                self.status = fetched.failed > 0 ? String(localized: "지도 \(String(describing: fetched.added))곳을 받았습니다 · \(String(describing: fetched.failed))곳은 다음에 다시 받습니다")
                    : String(localized: "지도 \(String(describing: fetched.added))곳을 받아 두었습니다")
            }
            guard thenAsk, current.allowsPublicServer, self.selectedTripID == tripID,
                  let rest = try await session.openStreetMapFetchEstimate(tripID: tripID, source: current.afterTakingWithoutPublicServer()),
                  rest.networkAreas > 0 else { return }
            self.mapDataEstimate = rest
        }
    }

    /// One day of one trip, for choices not yet read back.
    struct DayModeKey: Hashable {
        let tripID: UUID
        let dayID: String
    }

    /// The modes ruled out of a day as the owner chose them last: a choice not yet saved and read back
    /// counts, so a second click unsets what the first set.
    func dayUnusedModes(on day: TripRecallDay, in workspace: TripWorkspace) -> Set<TravelMode> {
        pendingDayUnusedModes[DayModeKey(tripID: workspace.revision.trip.id, dayID: day.id)] ?? workspace.unusedModes(onDay: day.id)
    }

    /// Rules one mode out of a day, or takes it back, on what the owner chose last.
    func setDayUnusedMode(_ mode: TravelMode, unused: Bool, on day: TripRecallDay, undoManager: UndoManager?) {
        guard let workspace = tripWorkspace, !workspace.isHistorical else { return }
        var modes = dayUnusedModes(on: day, in: workspace)
        if unused { modes.insert(mode) } else { modes.remove(mode) }
        setDayUnusedModes(modes, on: day, undoManager: undoManager)
    }

    /// Shows the day's modes at once and saves them behind the screen, one save after another, whatever
    /// else is running; each change is one undo step "이동 수단 바꾸기". The day's route is worked out
    /// again once, a moment after the last change.
    func setDayUnusedModes(_ modes: Set<TravelMode>, on day: TripRecallDay, undoManager: UndoManager?) {
        guard let workspace = tripWorkspace, !workspace.isHistorical else { return }
        let previous = dayUnusedModes(on: day, in: workspace)
        guard modes != previous else { return }
        applyDayUnusedModes(modes, replacing: previous, tripID: workspace.revision.trip.id, day: day,
            days: settledRecallDays(workspace), undoManager: undoManager)
    }

    /// Saves one day's modes for a trip, open or not: ⌘Z after leaving the trip still takes the choice
    /// back on that trip, and its day is worked out again when the trip is open again.
    private func applyDayUnusedModes(_ modes: Set<TravelMode>, replacing previous: Set<TravelMode>, tripID: UUID,
        day: TripRecallDay, days: [TripRecallDay], undoManager: UndoManager?) {
        guard let session else { return }
        let key = DayModeKey(tripID: tripID, dayID: day.id)
        pendingDayUnusedModes[key] = modes
        undoManager?.registerUndo(withTarget: self) { store in
            guard store.session === session else { return }
            // The trip's days as the itinerary shows them now when it is open, else as they were.
            let open = store.tripWorkspace.flatMap { $0.revision.trip.id == tripID && !$0.isHistorical ? $0 : nil }
            let current = open.map(store.settledRecallDays) ?? []
            store.applyDayUnusedModes(previous, replacing: modes, tripID: tripID,
                day: current.first { $0.id == day.id } ?? day, days: current.isEmpty ? days : current, undoManager: undoManager)
        }
        undoManager?.setActionName(String(localized: "이동 수단 바꾸기"))
        let earlier = dayUnusedModeWrites
        dayUnusedModeWrites = Task { @MainActor [weak self] in
            await earlier?.value
            do {
                _ = try await session.saveDayUnusedModes(tripID: tripID, day: day, modes: modes, days: days)
                // A trip left meanwhile reads the saved record when it opens again.
                guard let self, self.selectedTripID != tripID, self.pendingDayUnusedModes[key] == modes else { return }
                self.pendingDayUnusedModes[key] = nil
            } catch {
                guard let self else { return }
                if self.pendingDayUnusedModes[key] == modes { self.pendingDayUnusedModes[key] = nil }
                self.reportOnStatusLine("이날 이동 수단을 저장하지 못했습니다", error)
            }
        }
        dayUnusedModeDays[key] = day
        recalculateDayUnusedModeDays(after: .milliseconds(800))
    }

    /// Works out again, one day at a time, the open trip's days whose modes changed, once their saves
    /// are read back and after whatever route work is running or queued, never in its place. A day of a
    /// trip that is not open stays queued until that trip opens again (`resumeDayUnusedModeDays`).
    private func recalculateDayUnusedModeDays(after delay: Duration) {
        dayUnusedModeRecalculation?.cancel()
        dayUnusedModeRecalculation = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.dayUnusedModeWrites?.value
            guard !Task.isCancelled, let self, let tripID = self.selectedTripID,
                  self.dayUnusedModeDays.keys.contains(where: { $0.tripID == tripID }) else { return }
            do { try await self.refreshTripWorkspaceIfLoaded() }
            catch { self.reportOnStatusLine("이날 이동 수단을 읽어 오지 못했습니다", error); return }
            guard !Task.isCancelled, self.selectedTripID == tripID else { return }
            // Every choice made so far is saved and read back: what the screen shows is the saved record.
            self.pendingDayUnusedModes = self.pendingDayUnusedModes.filter { $0.key.tripID != tripID }
            while true {
                await self.waitForRouteWork()
                guard !Task.isCancelled, self.selectedTripID == tripID, let workspace = self.tripWorkspace,
                      workspace.revision.trip.id == tripID, !workspace.isHistorical,
                      let next = self.dayUnusedModeDays.filter({ $0.key.tripID == tripID })
                        .min(by: { $0.value.interval.start < $1.value.interval.start }) else { return }
                self.dayUnusedModeDays[next.key] = nil
                self.dayUnusedModeRecalculations += 1
                // The day as the itinerary shows it now; each day alone, so the rest of the trip keeps its roads.
                // On the status line: the window stays usable while that day's roads are found.
                let day = self.settledRecallDays(workspace).first { $0.id == next.key.dayID } ?? next.value
                self.analyzeSelectedTrip(restrictingTo: day, blocksWindow: false)
            }
        }
    }

    /// On opening a trip: days whose modes changed while another trip was open, or whose recalculation
    /// could not start, are worked out now.
    func resumeDayUnusedModeDays() {
        guard let tripID = selectedTripID, dayUnusedModeDays.keys.contains(where: { $0.tripID == tripID }) else { return }
        recalculateDayUnusedModeDays(after: .zero)
    }

    /// Returns once no library task, route matching or queued matching runs and the open trip has read in.
    private func waitForRouteWork() async {
        // Waiting on the matching does not cancel it.
        _ = await ownerWork.idle(of: [.libraryTask, .tripOpening, .routeMatching, .queuedMatching])
    }

    /// Keeps each day's ruled-out modes on the span the itinerary shows for that day now, once the trip's
    /// days are worked out: after a time zone or clock change moves a day, its moves still follow them.
    /// Not while the trip is still opening, whose refresh would cancel the opening's own last step.
    func alignDayUnusedModes() {
        guard let session, !isOpeningTrip, let workspace = tripWorkspace, !workspace.isHistorical else { return }
        let days = settledRecallDays(workspace)
        guard !days.isEmpty, workspace.dayUnusedModesDrift(from: days) else { return }
        let tripID = workspace.revision.trip.id
        Task { @MainActor [weak self] in
            do {
                guard await self?.ownerWork.idle(of: [.libraryTask, .tripOpening]) == true, let self, self.selectedTripID == tripID,
                      try await session.alignDayUnusedModes(tripID: tripID, days: days) != nil else { return }
                try await self.refreshTripWorkspaceIfLoaded()
            } catch { self?.reportOnStatusLine("이날 이동 수단을 저장하지 못했습니다", error) }
        }
    }

    /// The open trip is still being read or its routes checked; a failed opening is not in progress.
    var isOpeningTrip: Bool {
        switch recallOpening {
        case .opening?, .checkingRoutes?: true
        case .failed?, nil: false
        }
    }

    /// The trip's days once their time zones are worked out; none before, so a day's span is never
    /// taken from the trip's one zone while the real one is still being found.
    private func settledRecallDays(_ workspace: TripWorkspace) -> [TripRecallDay] {
        shownRecallChronology(for: workspace)?.days ?? []
    }

    /// A saved stage partition keeps its boundaries and the paths chosen for its other stages; the
    /// stage of this hop takes the new mode and is drawn by directions.
    /// `movementID`: the request's move, or the same move of a newer analysis, whose stages were carried
    /// there under new ids: the stage is then the one at `stageIndex` (`stageID` nil).
    func saveRouteStageMode(_ request: RecallOnlineRoadPlan.Request, movementID: UUID, stageID: UUID?, stageIndex: Int?,
                            mode: TravelMode, tripID: UUID) async throws {
        guard let session else { return }
        let partitions = try await session.recallRoutePartitionStates(tripID: tripID)
        let current: RecallRoutePartitionState?, stage: UUID?
        if let stageID {
            current = partitions.first { $0.revision.movementID == movementID && $0.stages.contains { $0.id == stageID } }; stage = stageID
        } else {
            current = partitions.first { $0.revision.movementID == movementID }
            stage = stageIndex.flatMap { index in current.flatMap { index < $0.stages.count ? $0.stages[index].id : nil } }
        }
        guard let current, let stageID = stage else {
            throw LibraryError.temporal(String(localized: "이 구간의 이동 단계가 바뀌었습니다. 목록을 다시 열어주세요."))
        }
        let boundaries = current.revision.stages.compactMap { value in
            value.stage.observationIDs.last.map { RecallRouteStageBoundary(endObservationID: $0, mode: value.stage.id == stageID ? mode : value.stage.mode) }
        }
        let dataset = current.revision.datasetID
        let radius = current.stages.compactMap { $0.proposal?.maximumSnapDistance }.first ??
            current.stages.flatMap(\.transportPaths).first?.maximumSnapDistance ?? 100
        let preview = try await session.prepareRecallRouteStages(tripID: tripID, movementID: movementID,
            datasetID: dataset, boundaries: boundaries, maximumSnapDistance: radius, automaticallySelectSources: dataset == nil)
        var choices: [RecallRouteStageChoice] = []
        for (before, after) in zip(current.stages, preview.stages) {
            let oldID = current.choices.first { $0.stageID == before.id }?.pathID
            var path: UUID?
            if before.id != stageID, let oldID {
                if let old = before.flightOptions.first(where: { $0.id == oldID }) {
                    path = try after.flightOptions.first(where: { try $0.matchesComputation(old) })?.id
                } else if let old = before.transitOptions.first(where: { $0.id == oldID }) {
                    path = try after.transitOptions.first(where: { try $0.matchesComputation(old) })?.id
                } else if let old = before.transportPaths.first(where: { $0.id == oldID }) {
                    path = after.transportPaths.first(where: { $0.matchesComputation(old) })?.id
                } else if let old = before.proposal?.options.first(where: { $0.id == oldID }) {
                    path = after.proposal?.options.first(where: { $0.path.geometry == old.path.geometry && $0.path.wayIDs == old.path.wayIDs && $0.snaps == old.snaps })?.id
                }
            }
            choices.append(.init(stageID: after.id, pathID: path))
        }
        // The other stages were reviewed when the partition was saved; this stage is left to directions.
        _ = try await session.acceptRecallRouteStages(preview, choices: choices, reason: "길찾기 목록에서 직접 고른 이동 수단",
            allowUnknownTransfers: true, allowUncertainFlightGeometry: true, allowWeakTransportGeometry: true)
    }
}
