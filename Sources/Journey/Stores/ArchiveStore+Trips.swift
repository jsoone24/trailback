import AppKit
import JourneyCore
import os

enum RecallOpeningState: Equatable {
    case opening
    case checkingRoutes
    case failed(String)
}

struct RecallOpeningSelection: Equatable {
    let library: ObjectIdentifier
    let trip: UUID
    let analysis: UUID?
}

extension ArchiveStore {
    /// Asks the local model what one photo shows. Passed to the train search only while 사진 장면 읽기 is on.
    /// The answer keeps the model's name, its reply and confidence; a lost or unreadable one is kept as such.
    /// How long finding one hop's road on this Mac took, for Console (no places or names).
    static let routeLog = Logger(subsystem: AppIdentity.logSubsystem, category: "routing")
    static let routeStepLog = Logger(subsystem: AppIdentity.logSubsystem, category: "route-steps")
    static let sceneReader: LocalAIAsker = askModelIfStillOn()

    var trips: [TripRevision] { snapshot?.trips.trips ?? [] }
    func refreshTripWorkspaceIfLoaded() async throws {
        // A photo taken out or put back shows the trip itself once its new analysis stands.
        if let session, let selectedTripID, !itinerary.membershipChanging {
            cancelRecallOpening()
            let analysisID = selectedTripAnalysisID
            let presentation = try await session.recallPresentation(tripID: selectedTripID, analysisID: analysisID)
            guard self.session === session, self.selectedTripID == selectedTripID, selectedTripAnalysisID == analysisID,
                  !itinerary.membershipChanging else { return }
            tripWorkspace = presentation.workspace
            recallMapState = presentation.map
            recallRoutePartitions = presentation.partitions
            loadRecallRailLines()
        }
    }
    /// While roads are matched behind the screen only the map's lines change: the workspace, photo
    /// placements and train rides stay as they are until the refresh at the end. A change to the trip or
    /// its analysis meanwhile refreshes everything.
    func refreshRecallMapIfLoaded() async throws {
        guard let session, let selectedTripID, let shown = tripWorkspace, !itinerary.membershipChanging else { return }
        let analysisID = selectedTripAnalysisID
        let presentation = try await session.recallPresentation(tripID: selectedTripID, analysisID: analysisID)
        guard self.session === session, self.selectedTripID == selectedTripID, selectedTripAnalysisID == analysisID,
              !itinerary.membershipChanging else { return }
        guard presentation.workspace.revision.id == shown.revision.id, presentation.workspace.analysis?.id == shown.analysis?.id,
              presentation.workspace.isAnalysisStale == shown.isAnalysisStale else { return try await refreshTripWorkspaceIfLoaded() }
        recallMapState = presentation.map
        recallRoutePartitions = presentation.partitions
    }
    func resetTripSelection() {
        inPlaceEdits.clear()
        cancelRecallOpening()
        stopBackgroundSceneReading()
        // Stopped, not let go: the handle stays until the run ends, so what waits on it keeps waiting.
        backgroundMatching.running?.cancel()
        hopModeSaves.clear()
        appleRecallDirections.reset()
        recallChronology = nil; recallChronologyKey = ""
        recallChronologyBuild?.task.cancel(); recallChronologyBuild = nil
        if let session { Task { await session.releaseOpenTripCaches() } }
        recallChronologyTripRevisionID = nil; recallChronologyAnalysisID = nil; recallChronologyTrip = nil; recallChronologyWasHistorical = false; recallChronologyError = ""
        recallAirportChapters = [:]; recallLocatedAirports = [:]; recallAirLegs = []; recallAirClockConflicts = []; recallAirLegError = ""; recallAirportCatalog = nil
        selectedTripID = nil; selectedTripAnalysisID = nil; tripWorkspace = nil; recallMapState = nil
        selectedTripCandidateID = nil; tripDraft = nil
        // What the map asked the itinerary to show belongs to the trip it was asked on.
        recallTimelineRevealRequest = nil; recallRevealPiece = nil; itinerary.namingOther = nil
        recallRoutePartitions = []
        // A drawing belongs to its trip; its undo steps go with it.
        closeRouteDrawing()
    }
    /// A photo this import added that no trip holds yet: the new trip offered after an import is proposed around it.
    func unassignedImportedPhoto(_ report: ImportReport) -> UUID? {
        let taken = Set(trips.flatMap(\.trip.photoIDs))
        return report.addedPhotoIDs.first { !taken.contains($0) }
    }
    /// `anchor` names the photo whose journey a new trip proposes; without one it is the selected photo.
    func editTrip(_ existing: TripRevision? = nil, around anchor: UUID? = nil) {
        // A library holds several trips. A new one starts from the photos that are not in a
        // trip yet, so its suggested period is that journey and not the whole library.
        let taken = Set(trips.flatMap(\.trip.photoIDs))
        let unassigned = photos.filter { !taken.contains($0.id) }
        // With every photo already in a trip, start empty rather than proposing the whole library again.
        let candidates = trips.isEmpty ? photos : unassigned
        // Those photos can be several journeys: the one the selected photo belongs to, or else the
        // latest, is proposed with only its photos selected and its days in the zone it was taken in.
        let proposal = existing == nil && !candidates.isEmpty ? snapshot.map {
            RecallPeriodProposal.propose(photos: candidates, temporal: $0.temporal, around: anchor ?? selectedPhotoID, fallbackTimeZone: .current)
        } : nil
        // Without an evidence-based period the editor starts with no dates rather than today.
        let seed = proposal?.interval ?? DateInterval(start: Date(), duration: 0)
        // A new trip starts with the location records that have readings in its suggested period.
        let sources = existing == nil ? proposal?.interval.flatMap { interval in
            snapshot.map { TripPhotoPeriodCatalog.overlappingSources($0.temporal, start: interval.start, end: interval.end) }
        } ?? [] : []
        tripDraft = TripDraft(existing: existing, start: seed.start, end: seed.end, zone: proposal?.timeZoneID,
            periodZones: existing.flatMap { periodZones(for: $0.trip) },
            photos: proposal.map { Array($0.photoIDs) } ?? candidates.map(\.id), sources: Array(sources), periodProposal: proposal,
            periodKnown: proposal?.interval != nil,
            unusedModes: TripDraft.loadedUnusedModes(editing: existing?.trip.id, workspace: tripWorkspace))
    }
    func saveTrip(_ draft: TripDraft, title: String, start: Date, end: Date, zone: String, photoIDs: Set<UUID>, sourceIDs: Set<UUID>,
                  unusedModes: Set<TravelMode>?) {
        guard let session else { return }
        // Only the modes not used changed: the trip itself is not saved again, so its analysis stands.
        let current = trips.first { $0.trip.id == draft.existingTripID }?.trip
        let unchanged = current.map { $0.title == title.trimmingCharacters(in: .whitespacesAndNewlines) && $0.start == start && $0.end == end
            && $0.timeZoneID == zone && Set($0.photoIDs) == photoIDs && Set($0.evidenceSourceIDs) == sourceIDs } ?? false
        perform(failure: String(localized: "여행을 저장하지 못했습니다")) {
            let revision: TripRevision
            if unchanged, let existing = self.trips.first(where: { $0.trip.id == draft.existingTripID }) { revision = existing }
            else {
                revision = try await session.saveTrip(id: draft.existingTripID, title: title, start: start, end: end, timeZoneID: zone, photoIDs: Array(photoIDs), evidenceSourceIDs: Array(sourceIDs))
            }
            if let unusedModes { try await session.saveTripUnusedModes(tripID: revision.trip.id, modes: unusedModes) }
            // Photos without a recorded time zone get the trip's, so they appear on its days.
            _ = try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: revision.trip.id)
            try await self.reloadSnapshot(session)
            self.selectedTripID = revision.trip.id
            self.selectedTripAnalysisID = nil
            try await self.refreshTripWorkspaceIfLoaded()
            self.tripDraft = nil
            self.selectedTripCandidateID = nil
            self.navigation = draft.destinationNavigation
            if draft.destinationNavigation == "planner" {
                self.plannerWorkspace = nil; self.plannerLoadedTripID = nil
            }
            self.status = String(localized: "여행을 저장했습니다")
            if draft.destinationNavigation != "planner" { self.analyzeTripAfterCurrentWork(tripID: revision.trip.id) }
        }
    }
    func loadTripWorkspace() {
        guard let session, !isBusy else { return }
        if selectedTripID == nil { selectedTripID = trips.first?.trip.id }
        guard let id = selectedTripID else { cancelRecallOpening(); tripWorkspace = nil; return }
        let selection = RecallOpeningSelection(library: ObjectIdentifier(session), trip: id, analysis: selectedTripAnalysisID)
        guard recallOpeningSelection != selection else { return }
        cancelRecallOpening()
        // Another trip: the previous one's lookups stop before this one's reads are queued on the library.
        // (A call already running there is not interrupted.)
        if tripWorkspace?.revision.trip.id != id { appleRecallDirections.reset() }
        let token = UUID()
        recallOpeningToken = token
        recallOpeningSelection = selection
        recallOpening = .opening
        recallOpeningsStarted &+= 1
        if tripWorkspace?.revision.trip.id != id || tripWorkspace?.isHistorical == true || selection.analysis != nil {
            tripWorkspace = nil; recallMapState = nil; recallRoutePartitions = []
            releaseRecallChronologyIfNotShown()
        }
        selectedTripCandidateID = nil
        selectedObservationID = nil
        recallOpeningTask = Task { [weak self] in
            do {
                // Saved writing is quick to read; show it before the route check, which can take a while.
                if let journals = try? await session.journalSnapshot(), let self, self.acceptsRecallOpening(token, selection) {
                    self.journalState = journals
                }
                let presentation = try await session.recallPresentation(tripID: id, analysisID: selection.analysis) { [weak self] preview in
                    Task { @MainActor [weak self] in
                        guard let self, self.acceptsRecallOpening(token, selection), self.recallOpening == .opening else { return }
                        self.recallOpening = .checkingRoutes
                        self.publishRecallPresentation(preview)
                    }
                }
                guard let self, self.acceptsRecallOpening(token, selection) else { return }
                // The preview came from the same workspace: its photo placements and rail lines are
                // already being read, so only the map with its road candidates is new.
                self.publishRecallPresentation(presentation, reloadingDetails: self.recallOpening != .checkingRoutes)
                self.recallOpening = nil
                self.followMissingOwnerRoads(tripID: id)
                self.settleOwnerBlockPlaces()
                self.resumeDayUnusedModeDays()
                let journals = try await session.journalSnapshot()
                guard self.acceptsRecallOpening(token, selection) else { return }
                self.journalState = journals
                self.cancelRecallOpening()
            } catch {
                guard let self, self.acceptsRecallOpening(token, selection) else { return }
                let mapReady = self.recallOpening == nil
                self.cancelRecallOpening()
                if !(error is CancellationError) {
                    if mapReady { self.reportOnStatusLine("하루 기록 목록을 읽지 못했습니다", error) }
                    else { self.recallOpening = .failed(OwnerErrorText(error).message) }
                }
            }
        }
    }

    /// The trip screen closed: its opening stops, and what the library kept to reopen it quickly
    /// (the trip's decoded road proposals and preview workspace) is let go.
    func leaveTripScreen() {
        cancelRecallOpening()
        itinerary.newRun.cancel()
        if let session { Task { await session.releaseOpenTripCaches() } }
    }
    /// On a memory warning the library lets go of what it keeps to reopen a trip quickly.
    func watchMemoryPressure() {
        guard memoryPressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let session = self.session else { return }
                self.releaseRecallChronologyIfNotShown()
                Task { await session.releaseOpenTripCaches() }
            }
        }
        source.resume()
        memoryPressureSource = source
    }
    func cancelRecallOpening() {
        recallOpeningToken = nil
        recallOpeningSelection = nil
        recallOpeningTask?.cancel()
        recallOpeningTask = nil
        recallOpening = nil
    }

    private func acceptsRecallOpening(_ token: UUID, _ selection: RecallOpeningSelection) -> Bool {
        recallOpeningToken == token && session.map(ObjectIdentifier.init) == selection.library &&
            selectedTripID == selection.trip && selectedTripAnalysisID == selection.analysis
    }

    /// A day's photos as the itinerary shows them: in time order, a new group after a half-hour
    /// pause or a move of a few hundred metres. Each group is one photo block, named by its time.
    /// Placing every photo of a long trip takes a while: it is worked out behind the screen, from what the
    /// screen shows now, so opening a day's record does not hold the window.
    func journalTimeline(photoIDs: [UUID], zoneID: String) async -> [JournalCell] {
        let workspace = tripWorkspace, library = photos
        // The days the itinerary reads its local clock from, while they are those of this workspace.
        let zoneDays = workspace.flatMap { shownRecallChronology(for: $0)?.days }
        return await Task.detached(priority: .userInitiated) {
            Self.journalTimeline(photoIDs: photoIDs, zoneID: zoneID, workspace: workspace, library: library, zoneDays: zoneDays)
        }.value
    }
    nonisolated private static func journalTimeline(photoIDs: [UUID], zoneID: String, workspace: TripWorkspace?, library: [PhotoRecord],
                                                    zoneDays: [TripRecallDay]?) -> [JournalCell] {
        let moments = Dictionary(uniqueKeysWithValues: (workspace?.photos ?? []).map { ($0.id, $0) })
        let records = Dictionary(library.map { ($0.id, $0.metadata) }, uniquingKeysWith: { first, _ in first })
        let placements: [UUID: GeoCoordinate] = workspace.map { PhotoFixFusion.placements($0.photos) { records[$0] } } ?? [:]
        let timed = photoIDs.compactMap { id -> (UUID, Date, GeoCoordinate?)? in
            guard let moment = moments[id], let time = moment.time else { return nil }
            let place: GeoCoordinate? = placements[id] ?? moment.coordinate
            return (id, time, place)
        }.sorted { $0.1 < $1.1 }
        var groups: [[(UUID, Date, GeoCoordinate?)]] = []
        for item in timed {
            if let last = groups.last?.last, item.1.timeIntervalSince(last.1) <= 30 * 60,
               !(last.2.flatMap { a in item.2.map { GeoMath.distance(a, $0) > 400 } } ?? false) {
                groups[groups.count - 1].append(item)
            } else { groups.append([item]) }
        }
        // The same local clock the itinerary shows at that moment (a flight day changes zone), as
        // `recallDisplayZone(at:in:)` reads it.
        let zone = { (date: Date) -> String in
            guard let workspace else { return zoneID }
            let fallback = workspace.revision.trip.timeZoneID
            return zoneDays?.first(where: { $0.contains(date) })?.timeZoneID(at: date, fallback: fallback) ?? fallback
        }
        let format = { (date: Date) in RecallText.time(date, zoneID: zone(date)) }
        var cells = groups.map { group -> JournalCell in
            let first = group[0].1, last = group[group.count - 1].1
            let title = group.count == 1 || format(first) == format(last) ? format(first) : "\(format(first))–\(format(last))"
            return JournalCell(kind: .photoGroup, title: title, photoIDs: group.map(\.0), coverPhotoID: group[0].0, origin: .sourceDraft)
        }
        let untimed = photoIDs.filter { moments[$0]?.time == nil }
        if !untimed.isEmpty { cells.append(JournalCell(kind: .photoGroup, title: "시각 미확인", photoIDs: untimed, coverPhotoID: untimed[0], origin: .sourceDraft)) }
        return cells
    }
    /// Saves the mode the owner chose for one hop. The mode is written where the plan reads it back: a
    /// saved stage keeps its own mode, any other hop keeps it as a reviewed choice,
    /// and for a walk, drive or ride its road is found on this Mac and saved (`followSavedHopMode`).
    /// One row's edit does not lock the window; other unsaved previews stay as they are.
    /// Every choice is one ⌘Z step. A hop kept as its move's review saves the earlier choice again; a saved
    /// stage is saved anew under another id, keeping its earlier versions in its own history,
    /// and its ⌘Z saves the earlier mode on the stage standing for the move then (`saveRouteModeAgain`).
    /// A stage chosen while photos are taken out and the route worked out again is saved
    /// once that work ends, on the same move (and the stage in the same place) of the analysis it leaves.
    /// `latest`: the stage in the same place is saved on, as a ⌘Z does, rather than
    /// the very one the request was read from, which an earlier save may have replaced; `replacing` is then the
    /// mode in force there, which the request may not show yet.
    func saveSegmentMode(_ request: RecallOnlineRoadPlan.Request, mode: TravelMode, undoManager: UndoManager? = nil, latest: Bool = false,
                         replacing: TravelMode? = nil) {
        guard let session, let tripID = selectedTripID, let analysisID = appleRecallDirections.plan?.analysisID else { return }
        let directions = appleRecallDirections
        // Stages get new ids with each analysis: the place of this one in its move's stages finds it again.
        let stageIndex = request.stageID.flatMap { stageID in
            recallRoutePartitions.first { $0.revision.movementID == request.movementID }?.stages.firstIndex { $0.id == stageID }
        }
        let routeToken = UUID()
        if request.stageID != nil {
            itinerary.waitingRouteModes[request.id] = routeToken
            if isBusy || ownerWork.isActive(Self.routeChangeWaitsFor) || routePassComing(for: tripID) {
                status = String(localized: "진행 중인 작업이 끝나면 이 이동을 \(String(describing: RecallStageText.mode(mode)))(으)로 저장합니다…")
            }
        }
        if request.stageID == nil {
            let history = hopModeHistory(movementID: request.movementID)
            registerHopModeUndo(movementID: request.movementID, before: history?.current, beforeName: history?.currentName,
                after: mode, previewID: request.id, undoManager: undoManager)
        } else if (replacing ?? request.mode) != mode, let undo = undoManager ?? NSApp?.mainWindow?.undoManager {
            let before = replacing ?? request.mode, movementID = request.movementID
            undo.registerUndo(withTarget: self) { store in
                store.saveRouteModeAgain(tripID: tripID, movementID: movementID, stageIndex: stageIndex,
                    mode: before, replacing: mode, undoManager: undo)
            }
            undo.setActionName(String(localized: "이동 수단 변경"))
        }
        // The row says the new mode at once; the save may wait behind road work on the library.
        let hold = request.stageID == nil ? directions.holdWhileSaving(mode, requestID: request.id) : nil
        Task { [weak self] in
            do {
                var movementID: UUID?
                if request.stageID != nil {
                    guard let moved = await self?.movementAfterRouteWork(tripID: tripID, analysisID: analysisID, movementID: request.movementID)
                    else {
                        if self?.itinerary.waitingRouteModes[request.id] == routeToken { self?.itinerary.waitingRouteModes[request.id] = nil }
                        // Another trip or library opened meanwhile: the choice goes with the trip it was made on.
                        guard self?.session === session, self?.selectedTripID == tripID else { return }
                        throw LibraryError.temporal(String(localized: "이 이동은 경로를 다시 찾으며 바뀌었습니다"))
                    }
                    // A later choice of the same hop made while this one waited is the one saved.
                    guard let self, self.itinerary.waitingRouteModes[request.id] == routeToken else { return }
                    self.itinerary.waitingRouteModes[request.id] = nil
                    if let stageID = request.stageID {
                        try await self.saveRouteStageMode(request, movementID: moved, stageID: moved == request.movementID && !latest ? stageID : nil,
                            stageIndex: stageIndex, mode: mode, tripID: tripID)
                    }
                } else {
                    // Kept on the move it was chosen on and on the same move of a newer analysis (`saveHopMode`).
                    movementID = try await session.reviewTripMove(tripID: tripID, analysisID: analysisID, movementID: request.movementID,
                        decision: .accepted, title: RecallStageText.mode(mode), mode: mode, reason: "길찾기 목록에서 직접 고른 이동 수단")
                    if movementID == nil {
                        _ = await self?.ownerWork.idle(of: [.libraryTask, .tripOpening])
                        movementID = try await session.carryTripMoveReview(tripID: tripID, analysisID: analysisID, movementID: request.movementID)
                    }
                }
                guard let self, self.session === session, self.selectedTripID == tripID else { return }
                try await self.reloadSnapshot(session)
                try await self.refreshTripWorkspaceIfLoaded()
                self.appleRecallDirections.discardPreview(request.id)
                if let hold { directions.saveLanded(hold) }
                self.status = String(localized: "이 이동을 \(String(describing: RecallStageText.mode(mode)))(으)로 저장했습니다")
                // A stage gets no road found here: its walk, drive or ride stays unconfirmed.
                if request.stageID != nil, [.walking, .road, .cycling].contains(mode) {
                    self.status = String(localized: "이 이동을 \(String(describing: RecallStageText.mode(mode)))(으)로 저장했습니다 · 지도에는 미확인으로 둡니다")
                }
                if request.stageID != nil || movementID != nil {
                    self.followSavedHopMode(movementID: movementID, mode: mode, tripID: tripID)
                }
            } catch {
                if let hold { directions.savingFailed(hold) }
                self?.reportOnStatusLine("이동 수단을 저장하지 못했습니다", error)
            }
        }
    }
    /// ⌘Z or ⇧⌘Z of a mode saved on a stage: the mode is saved again on the move's stage in the same place,
    /// as the plan has them now. With another trip open, or the move gone from
    /// the plan, the status line says so and nothing is saved.
    func saveRouteModeAgain(tripID: UUID, movementID: UUID, stageIndex: Int?, mode: TravelMode, replacing: TravelMode,
                            undoManager: UndoManager) {
        guard selectedTripID == tripID else { return }
        let requests = (appleRecallDirections.plan?.requests ?? []).filter { $0.movementID == movementID }
        let stageID = stageIndex.flatMap { index in
            recallRoutePartitions.first { $0.revision.movementID == movementID }.flatMap { index < $0.stages.count ? $0.stages[index].id : nil }
        }
        guard let request = requests.first(where: { $0.stageID != nil && $0.stageID == stageID }) else {
            status = String(localized: "이 이동은 경로를 다시 찾으며 바뀌어 이동 수단을 되돌리지 못했습니다"); return
        }
        saveSegmentMode(request, mode: mode, undoManager: undoManager, latest: true, replacing: replacing)
    }

    /// After a hop's mode is saved, or when the owner chooses a saved walk, drive or ride again while it
    /// has no road: a walk, drive or ride gets its road found on this Mac in the areas the
    /// library keeps and saved, so the map draws it now and on every later open; then the train lines
    /// follow the choice (a saved train is drawn on its railway, a saved other mode is not). It runs on
    /// the status line after a 동선 계산 still running, never in its place.
    func followSavedHopMode(movementID: UUID?, mode: TravelMode?, tripID: UUID) {
        guard let session else { return }
        let findsRoad = movementID != nil && mode.map { [.walking, .road, .cycling].contains($0) } == true
        // A search for this move that found nothing on an open is tried again with the new choice.
        if let movementID { ownerRoadSearches.remove(movementID) }
        // A follow-up already waiting for this trip takes this hop along: hops saved one after another are
        // followed by one pass, not by one whole pass each, so the next save never queues behind many.
        let shownAnalysis = tripWorkspace?.revision.trip.id == tripID ? tripWorkspace?.analysis?.id : nil
        guard hopModeSaves.queueFollow(tripID: tripID, movementID: movementID, road: findsRoad ? mode : nil, analysisID: shownAnalysis) else { return }
        let work: @MainActor () async throws -> Void = {
            // The hops saved until now; one saved from here on waits for the next follow-up.
            guard let follow = self.hopModeSaves.takeFollow(tripID: tripID) else { return }
            // What is still to be done, should newer route work stop this follow-up.
            var left = follow
            do {
                let steps = RouteCalculationSteps(scope: .savedHop(findsRoad: !follow.roads.isEmpty), trip: self.tripTitle(tripID), readsScenes: false)
                for (movementID, mode) in follow.roads {
                    self.showRouteStep(steps, .hopRoad)
                    // The train lines below follow the choice even when no road is saved or another trip is open.
                    do {
                        let clock = ContinuousClock(), started = clock.now
                        // Ground the library lacks around the move is taken from the offline map, never the public server.
                        let road = try await session.proposeOwnerRoad(tripID: tripID, movementID: movementID,
                            pullingFrom: await Self.mapDataSource().store)
                        let elapsed = started.duration(to: clock.now)
                        Self.routeLog.info("one-hop road save \(Int(elapsed / .milliseconds(1)), privacy: .public) ms, road \(road == nil ? "not found" : "saved", privacy: .public)")
                        if road == nil, self.session === session, self.selectedTripID == tripID {
                            self.status = String(localized: "이 이동을 \(String(describing: RecallStageText.mode(mode)))(으)로 저장했습니다 · 저장한 지도로는 경로를 잇지 못해 미확인으로 둡니다")
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { self.reportOnStatusLine("고른 수단으로 이 구간의 길을 맞추지 못했습니다", error) }
                    left.roadsFound(1)
                }
                // The roads found are drawn once, not once per hop.
                if !follow.roads.isEmpty, self.session === session, self.selectedTripID == tripID {
                    try await self.refreshTripWorkspaceIfLoaded()
                }
                guard self.session === session else { return }
                self.showRouteStep(steps, .hopRails)
                // With reading off no closure is passed: nothing is asked and no photo is marked as read.
                let access = await OfflinePlaceStoreOpener.shared.access(within: OfflineStoreAccess.patience)
                self.noteStoreBlock(access.block)
                let places = access.store
                // Only the saved hops are looked at for a train again: the rest of the trip keeps its lines.
                _ = try await session.inferRecallRailLines(tripID: tripID, scene: self.mayReadScenesNow ? Self.sceneReader : nil,
                    days: self.tripWorkspace?.revision.trip.id == tripID ? self.recallChronology?.days ?? [] : [], places: places,
                    moves: follow.wholeTrip ? nil : follow.moves)
                _ = try await session.inferRecallBusLabels(tripID: tripID, places: places)
                if self.selectedTripID == tripID { self.loadRecallRailLines() }
            } catch is CancellationError {
                // Stopped by newer route work (a pass over changed days, another 경로 다시 찾기), not by the owner's
                // 멈추기, which lets the run go at once: the hops are followed again, on the same moves in the
                // analysis that work leaves, once it has ended (`resumeQueuedFollows`).
                if self.session === session, self.selectedTripID == tripID, self.backgroundMatching.running != nil {
                    self.itinerary.followsToResume.append(left)
                    self.recalculateSoon([], tripID: tripID)
                }
                throw CancellationError()
            }
        }
        startRouteRefinementAfterCurrent(tripID: tripID, work)
    }
    /// On opening a trip: a move whose walk, drive or ride the owner saved but whose road was never
    /// looked for (its search waited behind another trip's 동선 계산 and was dropped when that trip was
    /// left) gets its road found now, behind the screen and after any matching still running, so the
    /// owner's choice is not lost. A move looked for once without a road is not tried again this run.
    /// So does an automatic long drive whose road the kept areas cannot join in its time and whose wider
    /// ground the offline map was not looked over for yet (`movesWantingWiderGround`), once per map.
    func followMissingOwnerRoads(tripID: UUID) {
        guard let session else { return }
        Task { [weak self] in
            guard let owned = try? await session.movesMissingOwnerRoad(tripID: tripID) else { return }
            var missing = owned
            if let store = await Self.mapDataSource().store,
               let wider = try? await session.movesWantingWiderGround(tripID: tripID, build: LibrarySession.widenedGroundBuild(store)) {
                missing += wider
            }
            guard let self, self.session === session, self.selectedTripID == tripID,
                  !Set(missing).isSubset(of: self.ownerRoadSearches) else { return }
            var steps = RouteCalculationSteps(scope: .savedHop(findsRoad: true), readsScenes: false)
            steps.skip(.hopRails)
            let shown = steps
            self.startRouteRefinementAfterCurrent(tripID: tripID) {
                self.showRouteStep(shown, .hopRoad)
                let store = await Self.mapDataSource().store
                let saved = try await session.proposeMissingOwnerRoads(tripID: tripID, pullingFrom: store) { done, total in
                    Task { @MainActor in self.showRouteStep(shown, .hopRoad, done: done, total: total, reported: true) }
                }
                self.ownerRoadSearches.formUnion(missing)
                if !saved.isEmpty, self.session === session, self.selectedTripID == tripID { try await self.refreshTripWorkspaceIfLoaded() }
            }
        }
    }
    /// Starts `work` behind the screen once the matching running now (and any queued after it) has
    /// ended, never in its place; dropped when the library or the open trip changed meanwhile.
    private func startRouteRefinementAfterCurrent(tripID: UUID, _ work: @escaping @MainActor () async throws -> Void) {
        guard let running = backgroundMatching.running else { startRouteRefinement(work); return }
        let session = session, matching = backgroundMatching
        Task { [weak self] in
            // Another hop saved meanwhile may have gone first.
            await matching.waitBehind(running)
            guard let self, self.session === session, self.selectedTripID == tripID else {
                // The trip or library changed: hops saved for it are followed when it is open again
                // (`followMissingOwnerRoads`); a save there from now on starts a follow-up of its own.
                self?.hopModeSaves.dropFollow(tripID: tripID)
                return
            }
            self.startRouteRefinement(work)
        }
    }
    /// Draws a train choice along the retained railway.
    func connectRailPreview() {
        appleRecallDirections.railRoute = { [weak self] request in
            guard let session = self?.session, let first = request.points.first, let last = request.points.last else { return nil }
            return try? await session.railwayPath(from: first.coordinate, to: last.coordinate,
                departure: first.time ?? request.start, arrival: last.time ?? request.end)
        }
    }
    /// Takes photos out of the open trip (they stay in the library) and out of its saved day records, and
    /// recalculates the days they were on. The change is one trip revision; undo puts the same photos back
    /// the same way. A photo without a capture time is on no day's route, so nothing is recalculated for it.
    func removeFromTrip(_ photoIDs: Set<UUID>, day: TripRecallDay?, undoManager: UndoManager?) {
        guard let workspace = tripWorkspace else { return }
        let days: [TripRecallDay]
        if let day { days = [day] } else {
            let times = workspace.photos.filter { photoIDs.contains($0.id) }.compactMap(\.time)
            days = ((try? recallDays(for: workspace)) ?? []).filter { day in times.contains(where: day.contains) }
        }
        changeTripMembership(removing: photoIDs, adding: [], days: days, restoring: [], undoManager: undoManager)
    }
    /// `landed` hears once whether the change was saved and read back: no when nothing changed, the save
    /// failed, or another trip opened while it waited. `roadsFrom` is the analysis the change undone was
    /// made from: the moves it brings back get the roads they had there (`analyzeTrip(restoringRoadsFrom:)`).
    /// `undo`: the owner's step for this change is already registered (a take-back that waited for a save); the
    /// change follows it as one with its undo registered here would, and nothing is registered.
    func changeTripMembership(removing: Set<UUID>, adding: Set<UUID>, days: [TripRecallDay], restoring journals: [JournalPhotoRemoval],
        undoManager: UndoManager?, landed: MembershipLanding? = nil, timeFollows: Bool = false, roadsFrom: AnalysisMark? = nil,
        undo: MembershipUndo? = nil) {
        guard session != nil, let workspace = tripWorkspace, !workspace.isHistorical else { undo?.state = .dropped; landed?.say(false); return }
        let trip = workspace.revision.trip
        // Photos already waiting to leave or come back count as gone or back, so a photo waiting to leave can
        // be put back and the change is made on the trip as the owner sees it.
        let waiting = itinerary.waitingMembership.flatMap { $0.tripID == trip.id ? $0 : nil }
        let photos = waiting?.photos(from: Set(trip.photoIDs)) ?? Set(trip.photoIDs)
        let removed = removing.intersection(photos), added = adding.subtracting(photos)
        guard !removed.isEmpty || !added.isEmpty else { undo?.state = .dropped; landed?.say(false); return }
        // Photos taken out leave the itinerary at once; the save below follows.
        itinerary.leaving.formUnion(removed); itinerary.leaving.subtract(added)
        let change = MembershipChange(removed: removed, added: added, days: days, journals: journals, roadsFrom: roadsFrom, landed: landed, undo: undo)
        guard isBusy || waiting != nil else {
            // The change gets its undo now, in the owner's own step: registered once it is saved, it went on top
            // of the undo of a photo taken out meanwhile, and a change made by ⌘Z or redo became a new undo
            // instead of that step's redo, so the next ⌘Z took the change back again.
            var change = change
            if let undoManager { change.undo = registerMembershipUndo(change, undoManager) }
            saveMembership([change], of: workspace, timeFollows: timeFollows); return
        }
        // Another photo taken out or put back while the days of the last one are recalculated: that pass stops,
        // and its days are recalculated with this change's, in one pass.
        if isBusy, let running = itinerary.recalculatingDays, running.tripID == trip.id {
            for day in running.days { itinerary.daysToRecalculate[day.id] = (trip.id, day) }
            if !running.keepsAirports { itinerary.queuedPassAddsPositions = true }
            // Recalculated even when this change does not land.
            recalculateSoon([], tripID: trip.id)
            Task { @MainActor [weak self] in
                // Only that pass: work begun since then is waited for as below.
                if self?.itinerary.recalculatingDays?.tripID == trip.id { await self?.cancelAndWait() }
            }
        }
        // Undo often comes while the days are still being recalculated: the change waits for that work
        // instead of being dropped, and goes ahead only while the same trip is still open.
        let tripID = trip.id
        status = removed.isEmpty ? String(localized: "진행 중인 작업이 끝나면 사진을 여행에 되돌립니다…") : String(localized: "진행 중인 작업이 끝나면 사진을 여행에서 뺍니다…")
        // A photo whose time is written next waits on its own, as it is saved without an analysis.
        guard !timeFollows else {
            Task { @MainActor [weak self] in
                // The save ends first; a trip it opened then reads in. Changes waiting to be saved go first.
                await Task.yield()
                _ = await self?.ownerWork.idle(of: [.libraryTask, .tripOpening])
                guard let self else { undo?.state = .dropped; landed?.say(false); return }
                guard self.tripWorkspace?.revision.trip.id == tripID else {
                    self.itinerary.leaving.subtract(removed)
                    undo?.state = .dropped
                    self.status = String(localized: "다른 여행을 열어 사진 변경을 적용하지 않았습니다."); landed?.say(false); return
                }
                self.changeTripMembership(removing: removing, adding: adding, days: days, restoring: journals, undoManager: undoManager, landed: landed, timeFollows: timeFollows, roadsFrom: roadsFrom, undo: undo)
            }
            return
        }
        waitForWork(change, tripID: tripID, undoManager: undoManager)
    }
    /// Changes made one after another while other work runs (photos taken out, undos putting them back, a
    /// photo put in a gap) wait together and are saved as one, with one analysis. Each gets its undo at once,
    /// so ⌘Z pressed meanwhile takes back the newest change, not one made before it; each caller waiting for
    /// its change hears whether it landed.
    private func waitForWork(_ change: MembershipChange, tripID: UUID, undoManager: UndoManager?) {
        var change = change
        if let undoManager { change.undo = registerMembershipUndo(change, undoManager) }
        if let other = itinerary.waitingMembership, other.tripID != tripID { dropWaiting(other.changes) }
        let joining = itinerary.waitingMembership?.tripID == tripID
        var waiting = itinerary.waitingMembership.flatMap { joining ? $0 : nil } ?? WaitingMembership(tripID: tripID)
        waiting.changes.append(change)
        itinerary.waitingMembership = waiting
        if joining { return }
        Task { @MainActor [weak self] in
            while let self, self.ownerWork.isActive([.libraryTask, .tripOpening]) { _ = await self.ownerWork.idle(of: [.libraryTask, .tripOpening]) }
            guard let self, let waiting = self.itinerary.waitingMembership, waiting.tripID == tripID else { return }
            self.itinerary.waitingMembership = nil
            guard !waiting.changes.isEmpty else { return }
            guard let workspace = self.tripWorkspace, workspace.revision.trip.id == tripID, !workspace.isHistorical else {
                self.dropWaiting(waiting.changes)
                self.status = String(localized: "다른 여행을 열어 사진 변경을 적용하지 않았습니다."); return
            }
            self.saveMembership(waiting.changes, of: workspace, timeFollows: false)
        }
    }
    /// Registers the undo of `change` before it is saved (`takeBack`).
    private func registerMembershipUndo(_ change: MembershipChange, _ undoManager: UndoManager) -> MembershipUndo {
        let undo = MembershipUndo()
        var kept = change
        kept.landed = nil; kept.undo = nil
        undoManager.registerUndo(withTarget: self) { [kept] store in store.takeBack(undo, kept, undoManager: undoManager) }
        undoManager.setActionName(kept.removed.isEmpty ? String(localized: "사진 되돌리기") : String(localized: "여행에서 사진 빼기"))
        return undo
    }
    /// Changes that will not be saved: their photos show again, and each caller hears it did not land.
    private func dropWaiting(_ changes: [MembershipChange]) {
        for change in changes {
            itinerary.leaving.subtract(change.removed)
            change.undo?.state = .dropped
            change.landed?.say(false)
        }
    }
    /// The undo of a change, registered when it was made: still waiting, the change leaves the queue and its
    /// photos show again; saved, the photos go back the way they left. One being saved is taken back once it
    /// is, with its redo registered now, in this step; that redo pressed before the photos went back only
    /// stops them going back. One that was dropped has nothing to take back.
    private func takeBack(_ undo: MembershipUndo, _ change: MembershipChange, undoManager: UndoManager?) {
        let name = change.removed.isEmpty ? String(localized: "사진 되돌리기") : String(localized: "여행에서 사진 빼기")
        switch undo.state {
        case .waiting:
            guard var waiting = itinerary.waitingMembership, let queued = waiting.takeOut(undo) else { return }
            itinerary.waitingMembership = waiting
            undo.state = .dropped
            itinerary.leaving.subtract(queued.removed.subtracting(waiting.removing))
            undoManager?.registerUndo(withTarget: self) { store in
                store.changeTripMembership(removing: change.removed, adding: change.added, days: change.days, restoring: change.journals,
                    undoManager: undoManager, roadsFrom: change.roadsFrom)
            }
            undoManager?.setActionName(name)
        case .saving:
            let later = DelayedTakeBack()
            undoManager?.registerUndo(withTarget: self) { store in
                guard let putBack = later.putBack else {
                    later.cancelled = true
                    undoManager?.registerUndo(withTarget: store) { $0.takeBack(undo, change, undoManager: undoManager) }
                    undoManager?.setActionName(name); return
                }
                // The take-back is on its way or saved: redo takes it back as any change, so one still being saved
                // is taken back once it is and one still waiting leaves the queue, instead of being made against a
                // trip that does not show it yet and lost.
                store.takeBack(putBack.undo, putBack.change, undoManager: undoManager)
            }
            undoManager?.setActionName(name)
            Task { @MainActor [weak self] in
                _ = await self?.ownerWork.idle(of: [.libraryTask])
                // Still being saved here means its save never ran.
                guard let self, !later.cancelled, undo.state == .saved else { return }
                // The take-back gets an undo of its own, which the redo registered above goes through; nothing is
                // registered now, as that redo is this step's.
                let back = MembershipUndo()
                later.putBack = (back, MembershipChange(removed: change.added, added: change.removed, days: change.days,
                    journals: undo.removals, roadsFrom: undo.before))
                undo.state = .dropped
                self.changeTripMembership(removing: change.added, adding: change.removed, days: change.days, restoring: undo.removals,
                    undoManager: nil, roadsFrom: undo.before, undo: back)
            }
        case .saved:
            undo.state = .dropped
            changeTripMembership(removing: change.added, adding: change.removed, days: change.days, restoring: undo.removals,
                undoManager: undoManager, roadsFrom: undo.before)
        case .dropped: break
        }
    }
    /// Saves `changes` of the open trip as one revision with one analysis. Each change's photos leave
    /// their day records in turn, so the undo of each gives back only its own.
    private func saveMembership(_ changes: [MembershipChange], of workspace: TripWorkspace, timeFollows: Bool) {
        guard let session, !isBusy else { dropWaiting(changes); return }
        let trip = workspace.revision.trip
        let before = Set(trip.photoIDs), after = WaitingMembership(tripID: trip.id, changes: changes).photos(from: before)
        let removed = before.subtracting(after), added = after.subtracting(before)
        let days = WaitingMembership(tripID: trip.id, changes: changes).days
        let roadsFrom = WaitingMembership(tripID: trip.id, changes: changes).roadsFrom
        guard !removed.isEmpty || !added.isEmpty else { dropWaiting(changes); return }
        for change in changes { change.undo?.state = .saving }
        perform(blocksWindow: false) {
            self.activity = removed.isEmpty ? String(localized: "사진을 여행에 되돌리는 중…") : String(localized: "사진을 여행에서 빼는 중…")
            var removals: [[JournalPhotoRemoval]] = []
            // From the save until the new analysis stands, no other refresh shows the trip (`membershipChanging`).
            // A whole-trip run behind the screen is stopped when a pass over the days follows (it would stop it a
            // moment later): its analysis is replaced here, and the pass looks for the trip's train rides and
            // airports, as the stopped run's trip-wide pass never finished (`TripWidePass`).
            if !days.isEmpty { self.backgroundMatching.running?.cancel() }
            self.itinerary.membershipChanging = true
            defer { self.itinerary.membershipChanging = false }
            do {
                _ = try await session.saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
                    photoIDs: Array(after), evidenceSourceIDs: trip.evidenceSourceIDs)
                // The day records follow: undo gives each record its photos back, and a removed photo leaves them.
                // Records are given back first, as a record rewritten by a removal is no longer the one to give back.
                var changed: [JournalPhotoRemoval] = []
                for change in changes { changed += try await session.restoreTripJournals(change.journals) }
                for change in changes {
                    let out = try await session.removePhotosFromTripJournals(tripID: trip.id, photoIDs: change.removed.intersection(removed))
                    removals.append(out); changed += out
                }
                if !changed.isEmpty { try await self.journalRecordsChanged(changed, removing: removed, adding: added) }
                if removed.contains(self.selectedPhotoID ?? UUID()) { self.selectedPhotoID = nil }
                // The new revision is analysed before it is shown, once for every photo of the change, so the map
                // goes from the old roads straight to the new analysis, never through a stale one that hides them
                // all. Every road whose move is unchanged goes along, on the changed days too; only the moves into
                // and out of the photos lose theirs (their ends changed), and the pass below matches those.
                // A photo whose time is written next is analysed by that write, from the old analysis: placed here
                // at its own time first, it could split a move that write never looks at again.
                // An analysis gone stale by a time or place edit whose own pass has not run yet is worked out
                // again here too: roads are carried move by move, only where a move's points and photos are
                // unchanged, so the edited photos' moves keep none and that pass matches them. The trip-wide pass
                // does not follow then, as the edit's days would be left out of what it still has to look at.
                if !timeFollows, let previous = workspace.analysis,
                   let next = try? await session.analyzeTrip(tripID: trip.id, photoEvidence: .exifGPSAndCorrections,
                        carryingUnchangedRoads: true, restoringRoadsFrom: roadsFrom?.id) {
                    if !workspace.isAnalysisStale {
                        self.tripWidePassFollows(tripID: trip.id, from: previous.id, to: next.id, days: days, addsPositions: !added.isEmpty)
                    }
                }
                // A photo put back may stand where no airport was looked for: the next pass collects them again.
                if !added.isEmpty { self.itinerary.tripWidePasses[trip.id]?.airportsHold = false }
                self.itinerary.membershipChanging = false
                try await self.reloadSnapshot(session)
                try await self.refreshTripWorkspaceIfLoaded()
                self.itinerary.leaving.subtract(removed)
            } catch {
                // What could not be saved shows again, as it is.
                self.itinerary.membershipChanging = false
                _ = try? await self.reloadSnapshot(session)
                try? await self.refreshTripWorkspaceIfLoaded()
                self.dropWaiting(changes)
                throw error
            }
            // Undo gives the moves it brings back the roads they had before this change, from the last analysis
            // even when it was stale: the roads come back only for moves it has as they are.
            let mark = workspace.analysis.map { AnalysisMark(id: $0.id, made: $0.generatedAt) }
            for (change, out) in zip(changes, removals) {
                change.landed?.say(true)
                change.undo?.removals = out; change.undo?.before = mark; change.undo?.state = .saved
            }
            self.status = removed.isEmpty ? String(localized: "\(String(describing: AppLanguage.photos(added.count, prefixed: true)))을 여행에 되돌렸습니다.") : String(localized: "\(String(describing: AppLanguage.photos(removed.count, prefixed: true)))을 여행에서 뺐습니다. 사진은 보관함에 남아 있습니다 · ⌘Z로 되돌리기")
            // The route of those days is recalculated without (or with) the photos; other days keep theirs.
            self.recalculateSoon(days, tripID: trip.id)
        }
    }
    /// Works out the route of `days` again a moment after the last of several changes in a row: every day
    /// queued in one pass, in the status line rather than over the window (`recalculateMovesWithoutRoad`).
    /// The photos queued by edits made meanwhile go along (`QueuedRoutePass`), and the saved hops whose
    /// follow-up newer work stopped are followed again after that pass, so nothing the owner did while the
    /// trip was busy is refused, lost or worked out once per change.
    func recalculateSoon(_ days: [TripRecallDay], tripID: UUID, after delay: Duration = .seconds(1)) {
        for day in days { itinerary.daysToRecalculate[day.id] = (tripID, day) }
        guard itinerary.hasQueuedRouteWork else { return }
        itinerary.recalculation?.cancel()
        itinerary.recalculation = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            while !Task.isCancelled, let self, self.itinerary.hasQueuedRouteWork {
                // A trip still being read in has no workspace yet to place the queued photos on.
                if self.isBusy || self.ownerWork.isActive([.tripOpening]) {
                    _ = await self.ownerWork.idle(of: [.libraryTask, .tripOpening]); continue
                }
                // An edit still being written would leave the pass stale at its first road.
                await self.inPlaceEditsWritten()
                if Task.isCancelled || self.isBusy { continue }
                if let pass = self.takeQueuedRoutePass() {
                    switch pass {
                    case .photos(let photos, let previousTimes): self.analyzeSelectedTrip(usingPhotos: photos, previousTimes: previousTimes)
                    case .days(let days, let keepsAirports): self.recalculateMovesWithoutRoad(on: days, keepsAirports: keepsAirports)
                    }
                    continue
                }
                guard await self.resumeQueuedFollows() else { return }
            }
        }
    }
    /// Queues the moves into and out of `photos` (and the days a retime moved them from) for the next pass.
    func recalculateSoon(photos: Set<UUID>, previousTimes: [Date] = [], days: [TripRecallDay] = [], tripID: UUID) {
        if let queued = itinerary.photosToRecalculate, queued.tripID != tripID { itinerary.photosToRecalculate = nil }
        if !photos.isEmpty || !previousTimes.isEmpty {
            var queued = itinerary.photosToRecalculate ?? (tripID, [], [])
            queued.photos.formUnion(photos); queued.previousTimes += previousTimes
            itinerary.photosToRecalculate = queued
        }
        itinerary.queuedPassAddsPositions = true
        // The edits queued already waited for the owner to pause.
        recalculateSoon(days, tripID: tripID, after: .zero)
    }
    /// Takes the open trip's queued days and photos out of the queue as one pass; those of another trip go.
    private func takeQueuedRoutePass() -> QueuedRoutePass? {
        let tripID = selectedTripID
        let days = itinerary.daysToRecalculate.values.filter { $0.tripID == tripID }.map(\.day)
        let photos = itinerary.photosToRecalculate.flatMap { $0.tripID == tripID ? $0 : nil }
        let addsPositions = itinerary.queuedPassAddsPositions
        itinerary.daysToRecalculate = [:]; itinerary.photosToRecalculate = nil; itinerary.queuedPassAddsPositions = false
        guard !days.isEmpty || photos != nil, let workspace = tripWorkspace, workspace.revision.trip.id == tripID,
              !workspace.isHistorical else { return nil }
        let times = Dictionary(workspace.photos.compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
        return QueuedRoutePass.merging(days: TripWidePass.union(days, []), photos: photos?.photos ?? [], previousTimes: photos?.previousTimes ?? [],
            addsPositions: addsPositions, photoTimes: times, tripDays: (try? recallDays(for: workspace)) ?? [])
    }
    /// The saved hops whose follow-up newer route work stopped are followed again, each on its move in the
    /// analysis that work left. False while that analysis is still to be worked out again: they wait for the
    /// pass the change that made it stale queues. A move the analysis no longer has goes; its saved road is
    /// looked for the next time the trip opens (`followMissingOwnerRoads`).
    private func resumeQueuedFollows() async -> Bool {
        _ = await ownerWork.idle(of: [.libraryTask, .tripOpening])
        guard !Task.isCancelled, !isBusy else { return true }
        let tripID = selectedTripID
        let follows = itinerary.followsToResume.filter { $0.tripID == tripID }
        itinerary.followsToResume = []
        guard let session, let tripID, !follows.isEmpty else { return true }
        guard let now = try? await session.tripWorkspace(tripID: tripID), !now.isAnalysisStale, now.analysis != nil else {
            if selectedTripID == tripID { itinerary.followsToResume += follows }
            return false
        }
        guard self.session === session, selectedTripID == tripID else { return true }
        // Every move is found first, so the hops join one follow-up rather than starting one each.
        var moved: [(UUID, TravelMode?)] = [], wholeTrip = false
        for follow in follows {
            wholeTrip = wholeTrip || follow.wholeTrip
            let roads = Dictionary(follow.roads, uniquingKeysWith: { _, last in last })
            for movementID in follow.moves {
                guard let analysisID = follow.analyses[movementID],
                      let now = try? await session.carryTripMoveReview(tripID: tripID, analysisID: analysisID, movementID: movementID) else { continue }
                moved.append((now, roads[movementID]))
            }
        }
        guard self.session === session, selectedTripID == tripID else { return true }
        if wholeTrip { followSavedHopMode(movementID: nil, mode: nil, tripID: tripID) }
        for (movementID, mode) in moved { followSavedHopMode(movementID: movementID, mode: mode, tripID: tripID) }
        return true
    }
    /// The open trip's pass now covers `next`, worked out from `previous` for a change on `days`, when it covered `previous`.
    func tripWidePassFollows(tripID: UUID, from previous: UUID, to next: UUID, days: [TripRecallDay], addsPositions: Bool) {
        guard previous != next, let pass = itinerary.tripWidePasses[tripID] else { return }
        itinerary.tripWidePasses[tripID] = pass.following(from: previous, to: next, days: days, addsPositions: addsPositions)
    }
    /// Day records rewritten because their trip's photos changed: the list and any open record follow them.
    func journalRecordsChanged(_ changes: [JournalPhotoRemoval], removing: Set<UUID>, adding: Set<UUID>) async throws {
        guard let session else { return }
        journalState = try await session.journalSnapshot()
        let changed = Set(changes.map(\.journalID))
        if let open = journalWorkspace, changed.contains(open.day.id) { journalWorkspace = try await session.journalWorkspace(journalID: open.day.id) }
        if let draft = journalRecoveryDraft, changed.contains(draft.day.id), let revision = journalState?.revision(for: draft.day.id) {
            draft.rebase(on: revision, removing: removing, adding: adding)
        }
    }
    func startRouteRefinement(_ work: @escaping @MainActor () async throws -> Void) {
        // The first line names the trip, as every later step's line does, since it shows on every screen.
        let trip = selectedTripID.flatMap(tripTitle).flatMap { $0.isEmpty ? nil : $0 }
        refineActivity = trip.map { String(localized: "\(String(describing: $0)) · 경로 찾는 중…") } ?? String(localized: "경로 찾는 중…"); refineActivityHelp = nil; refineProgress = 0; refineDeterminate = false
        refineRouteRun = nil; refineRouteShown = nil
        if !isRefiningRoute { isRefiningRoute = true }
        if refiningTripID != selectedTripID { refiningTripID = selectedTripID }
        // A cancelled run can end after the next one started: it then leaves the next one's handle and line alone.
        backgroundMatching.start { token in
            Task { [weak self] in
                var failure: (any Error)?
                do { try await work() }
                catch is CancellationError {}
                catch { failure = error }
                guard let self, self.backgroundMatching.isCurrent(token) else { return }
                if let failure { self.reportOnStatusLine("경로를 다 찾지 못했습니다", failure) }
                self.refineActivity = ""; self.refineActivityHelp = nil; self.backgroundMatching.running = nil; self.isRefiningRoute = false
                self.refiningTripID = nil
                self.startBackgroundSceneReading()
            }
        }
    }
    /// Shows where a 경로 다시 찾기 is: the analysis, and a calculation of one day or one photo, on the line of
    /// the running task; the rest of a whole-trip calculation and a saved hop's road on the line of the
    /// work behind the screen. The calculation itself takes the line with each step; a count it
    /// `reported` from the library is shown only while the line is still its own, so one that arrives
    /// after its work ended is dropped. A stream of counts redraws the line a few times a second.
    func showRouteStep(_ steps: RouteCalculationSteps, _ step: RouteCalculationSteps.Step, doing: String? = nil,
        done: Int? = nil, total: Int? = nil, reported: Bool = false) {
        let onTaskLine: Bool
        switch steps.scope {
        case .day, .photo: onTaskLine = true
        case .wholeTrip: onTaskLine = step == .analysis
        case .savedHop: onTaskLine = false
        }
        guard onTaskLine ? isBusy : backgroundMatching.running != nil else { return }
        if reported {
            guard (onTaskLine ? taskRouteRun : refineRouteRun) == steps.run else { return }
        } else if onTaskLine { taskRouteRun = steps.run } else { refineRouteRun = steps.run }
        // Each step's start is kept in the unified log, so where a slow recalculation's minutes went is read off
        // `log show --predicate 'category == "route-steps"'` afterwards instead of guessed; its counts are not kept.
        if !reported {
            if done == nil { Self.routeStepLog.notice("\(String(describing: step), privacy: .public) \(steps.scope == .wholeTrip ? "trip" : "part", privacy: .public)") }
            else { Self.routeStepLog.info("\(String(describing: step), privacy: .public) \(done ?? -1)/\(total ?? -1)") }
        }
        let shown = RouteCalculationSteps.Shown(run: steps.run, step: step, doing: doing, done: done, total: total, at: Date())
        guard RouteCalculationSteps.shows(shown, after: onTaskLine ? taskRouteShown : refineRouteShown) else { return }
        if onTaskLine { taskRouteShown = shown } else { refineRouteShown = shown }
        let text = steps.line(step, doing: doing, done: done, total: total)
        let help = steps.detail(step, done: done, total: total).map { RouteCalculationSteps.LineHelp(line: text, help: $0) }
        let fraction = RouteCalculationSteps.fraction(done: done, total: total)
        if onTaskLine {
            if activity != text { activity = text }
            if activityHelp != help { activityHelp = help }
            if progress != (fraction ?? 0) { progress = fraction ?? 0 }
            if progressIsDeterminate != (fraction != nil) { progressIsDeterminate = fraction != nil }
        } else {
            if refineActivity != text { refineActivity = text }
            if refineActivityHelp != help { refineActivityHelp = help }
            if refineProgress != (fraction ?? 0) { refineProgress = fraction ?? 0 }
            if refineDeterminate != (fraction != nil) { refineDeterminate = fraction != nil }
        }
    }
    func cancelRouteRefinement() {
        guard backgroundMatching.cancel() else { return }
        refineActivity = ""; refineActivityHelp = nil; isRefiningRoute = false
        refiningTripID = nil
        status = String(localized: "경로 찾기를 멈췄습니다 · 다시 누르면 남은 이동만 찾습니다")
    }
    private func publishRecallPresentation(_ presentation: RecallPresentation, reloadingDetails: Bool = true) {
        tripWorkspace = presentation.workspace
        recallMapState = presentation.map
        recallRoutePartitions = presentation.partitions
        if reloadingDetails { loadRecallRailLines() }
    }
    /// Only lines inferred from the analysis on screen are drawn.
    func loadRecallRailLines() {
        connectRailPreview()
        reloadPhotoPlacements()
        guard let session, let workspace = tripWorkspace else {
            recallRailLines = []; recallTransitLabels = []; recallLandmarkVisits = nil; loadPlaceStops(tripID: nil); moveJoinSpans = []; return
        }
        let trip = workspace.revision.trip.id, analysis = workspace.analysis?.id
        loadPlaceStops(tripID: workspace.isHistorical ? nil : trip)
        loadMoveJoins()
        Task { [weak self] in
            let lines = (try? await session.recallRailLines(tripID: trip)) ?? []
            let labels = (try? await session.recallTransitLabels(tripID: trip)) ?? []
            let landmarks = try? await session.recallLandmarkVisits(tripID: trip)
            guard let self, self.tripWorkspace?.revision.trip.id == trip, self.tripWorkspace?.analysis?.id == analysis else { return }
            self.recallLandmarkVisits = landmarks
            self.recallRailLines = workspace.isAnalysisStale ? [] : lines.filter { $0.analysisID == analysis }
            self.recallTransitLabels = workspace.isAnalysisStale ? [] : labels.filter { $0.analysisID == analysis }
        }
    }
    func editRecallJournal(_ day: TripRecallDay) { startInlineJournal(day, insert: nil, before: nil) }

    /// Writing happens in the itinerary itself, which is always open for it: the day's record opens right
    /// where it is shown the first time the owner writes or moves something there. `insert` adds a memo or
    /// an empty photo block in front of the photo `before` (at the day's end without one); `then` goes on
    /// with the open record. Another day's open record is saved first and steps aside.
    func startInlineJournal(_ day: TripRecallDay, insert kind: JournalCell.Kind?, before photoID: UUID?, undoManager: UndoManager? = nil,
                            then: ((JournalEditorDraft) -> Void)? = nil) {
        guard let session, let tripID = selectedTripID else { return }
        // While a record opens, whatever else is asked of the itinerary's records waits for it to be ready.
        if journalOpening {
            Task { @MainActor [weak self] in
                while self?.journalOpening == true { try? await Task.sleep(for: .milliseconds(50)) }
                guard let self, self.session === session, self.selectedTripID == tripID, self.navigation == "trips" else { return }
                self.startInlineJournal(day, insert: kind, before: photoID, undoManager: undoManager, then: then)
            }
            return
        }
        if let draft = inlineJournalDraft(for: day) {
            if let kind { insertInlineCell(kind, before: photoID, in: draft, undoManager: undoManager, unsaved: draft.isDirty) }
            then?(draft)
            return
        }
        if let open = journalEditorDraft, navigation == "trips", open.day.tripID == tripID, !open.hasInvalidNotebookEdits, !showsJournalCloseConfirmation {
            Task { @MainActor [weak self] in
                guard let self else { return }
                // A memo just added there and left empty goes, rather than being saved with the record.
                open.dropNewNoteIfEmpty(undoManager: undoManager)
                if open.isDirty { self.saveJournalEditor() }
                while self.journalSaving { try? await Task.sleep(for: .milliseconds(50)) }
                // A save that failed keeps the record open with its error, where it is written.
                guard self.journalEditorDraft === open, !open.isDirty else { return }
                // Its edits stay on the undo stack: undoing one opens this record again first.
                self.parkItineraryJournal(open)
                self.journalEditorDraft = nil; self.journalRecoveryDraft = nil; self.journalError = ""
                self.startInlineJournal(day, insert: kind, before: photoID, undoManager: undoManager, then: then)
            }
            return
        }
        guard !protectJournalEdits() else { return }
        // Opening a record is quick: it neither locks the window nor holds up the itinerary's controls. Route
        // work leaves day records alone, so a record opens at once while a route is worked out; while work
        // that may change day records runs (photos leaving the trip are taken out of them), what the owner
        // asked for waits for that step instead of being dropped.
        guard !journalSavesWait else {
            let waiting = String(localized: "진행 중인 작업이 끝나면 하루 기록을 엽니다…")
            status = waiting
            Task { @MainActor [weak self] in
                guard await self?.journalsWritable() == true, let self, self.selectedTripID == tripID, self.navigation == "trips" else { return }
                if self.status == waiting { self.status = "" }
                self.startInlineJournal(day, insert: kind, before: photoID, undoManager: undoManager, then: then)
            }
            return
        }
        journalOpening = true
        let open = journalEditorDraft
        let opening = Self.journalOpeningStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.journalOpening = false; if self.status == opening { self.status = "" } }
            // A record already saved opens from what the itinerary shows of it, without waiting for the
            // library, which is busy right after launch; only a day's first record is written there, and
            // while route work holds the library that can take a moment: the status line says so.
            let held = self.journalState
            let saved = held?.savedWorkspace(tripID: tripID, day: day.id)
            if saved == nil { self.status = opening }
            if saved == nil { await self.photoWatching.pauseAndWait() } else { self.photoWatching.pauseCurrentWork() }
            do {
                let workspace: JournalWorkspace, state: JournalSnapshot
                if let saved, let held { workspace = saved; state = held }
                else { (workspace, state) = try await session.startJournalTravelDayWithSnapshot(tripID: tripID, day: day) }
                // A record without blocks yet gets them from the itinerary's photo groups, worked out before
                // the record shows: from then on it is whole, with nothing left to wait for.
                let timeline = workspace.revision.cells == nil
                    ? await self.journalTimeline(photoIDs: workspace.revision.photoIDs, zoneID: workspace.day.timeZoneID) : nil
                // The trip or the record open changed while this ran: that one stays.
                guard self.selectedTripID == tripID, self.journalEditorDraft === open, !self.protectJournalEdits() else { return }
                self.journalWorkspace = workspace; self.journalState = state
                self.editJournal()
                guard let draft = self.journalEditorDraft else { return }
                if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    draft.title = String(localized: "\(String(describing: self.tripWorkspace?.revision.trip.title ?? String(localized: "여행"))) · \(String(describing: day.number))일차")
                }
                // Photos other than those grouped (writing kept from before) go in one block instead.
                if draft.notebook == nil { try draft.enableNotebook(timeline: timeline) }
                // Each photo block of the owner's is one run of the day's photos in capture order again.
                if let times = self.runTimes(for: draft.day) { draft.normalizeRuns(times: times) }
                // Just opened: nothing in it is the owner's yet.
                if let kind { self.insertInlineCell(kind, before: photoID, in: draft, undoManager: undoManager, unsaved: false) }
                then?(draft)
            } catch { self.reportOnStatusLine("하루 기록을 열지 못했습니다", error) }
        }
    }
    /// The record being written in this trip day, if it is open.
    func inlineJournalDraft(for day: TripRecallDay) -> JournalEditorDraft? {
        guard let draft = journalEditorDraft, navigation == "trips", draft.day.tripID == selectedTripID, draft.day.day == day.id else { return nil }
        return draft
    }
    /// Capture times of the open trip's photos: where the itinerary shows each one.
    var itineraryPhotoTimes: [UUID: Date] {
        Dictionary(inPlaceEdits.shown(tripWorkspace?.photos ?? []).compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }
    private func insertInlineCell(_ kind: JournalCell.Kind, before photoID: UUID?, in draft: JournalEditorDraft, undoManager: UndoManager?, unsaved: Bool) {
        // Only a memo is added empty: a photo block is always cut out of the day's photos (`JournalPhotoRuns`).
        guard kind == .note else { return }
        let times = itineraryPhotoTimes
        let cell = JournalCell(kind: .note)
        draft.edit(String(localized: "글 추가"), store: self, undoManager: undoManager) { notebook in
            try notebook.insertInItinerary(cell, before: photoID, times: times)
        }
        // New writing takes the cursor at once; left without a word, it goes again.
        if draft.notebookEditingCells.contains(where: { $0.id == cell.id }) { draft.focusCellID = cell.id; draft.markNewNote(cell.id, holdsSaves: !unsaved) }
    }
    func openRecallChapterAssistant(_ day: TripRecallDay) {
        guard let session, let tripID = selectedTripID, !isBusy, !protectJournalEdits() else { return }
        perform {
            self.activity = String(localized: "하루 기록의 사진과 자료를 여는 중…")
            let journal = try await session.startJournalTravelDay(tripID: tripID, day: day)
            guard self.session === session, self.selectedTripID == tripID else { return }
            self.journalWorkspace = journal
            self.journalState = try await session.journalSnapshot()
            self.journalDate = JournalText.date(journal.day.displayDate, zoneID: journal.day.timeZoneID) ?? self.journalDate
            self.journalChapterRequestDayID = journal.day.id
            self.navigation = "journal"
        }
    }
    /// Works out the open trip's route behind the screen: the window stays usable, and the status line
    /// shows how far it has got with a way to stop it. With the analysis current it goes on with what is
    /// left: saved map areas, roads already matched for the same request and photos already read are kept.
    /// While a run is going it is not started again (stopping it is on the status line).
    /// With no offline map connected, no hosted road pack to fetch from and the public server allowed, the
    /// owner is asked first whether the trip's area boxes may be sent to OpenStreetMap (`publicServerAsk`);
    /// runs nobody pressed never send there.
    func analyzeSelectedTrip() {
        guard !isBusy, !isRefiningRoute, let tripID = selectedTripID else { return }
        Task { @MainActor [weak self] in
            let source = await Self.mapDataSource()
            guard let self, self.selectedTripID == tripID, !self.isBusy, !self.isRefiningRoute else { return }
            if source.asksBeforeSending { self.publicServerAsk = tripID }
            else { self.analyzeSelectedTrip(day: nil, photoIDs: [], groupCoincidentPhotos: false, blocksWindow: false) }
        }
    }

    /// The owner's answer to `publicServerAsk`: the run goes on either way; without agreement the areas
    /// the library lacks are drawn unconfirmed, and the map offer after the run is not made.
    func answerPublicServerAsk(_ tripID: UUID, sends: Bool) {
        publicServerAsk = nil
        guard selectedTripID == tripID else { return }
        guard !isBusy, !isRefiningRoute else {
            status = String(localized: "다른 작업이 끝난 뒤 경로 다시 찾기를 다시 눌러 주세요")
            return
        }
        if !sends { mapDataOfferedTripIDs.insert(tripID) }
        analyzeSelectedTrip(day: nil, photoIDs: [], groupCoincidentPhotos: false, blocksWindow: false, sendsToPublicServer: sends)
    }

    /// After a save, added photos or imported location records changed the trip: works its route out
    /// again once that work has ended. Opening a trip never starts it.
    func analyzeTripAfterCurrentWork(tripID: UUID) {
        Task { [weak self] in
            // The save ends first; a trip it opened then reads in.
            guard await self?.ownerWork.idle(of: [.libraryTask, .tripOpening]) == true,
                  let self, self.selectedTripID == tripID, let workspace = self.tripWorkspace,
                  workspace.revision.trip.id == tripID, !workspace.isHistorical,
                  workspace.analysis == nil || workspace.isAnalysisStale else { return }
            self.analyzeSelectedTrip(restrictingTo: nil, blocksWindow: false)
        }
    }

    /// The sidebar's 경로 다시 찾기 for a trip: the trip opens, then its route is worked out again.
    func analyzeTrip(_ tripID: UUID) {
        guard !isBusy, !isRefiningRoute else { return }
        openTrip(tripID) { store in store.analyzeSelectedTrip() }
    }
    /// 모든 사진's 이 여행에서 보기: the photo's trip opens on the photo's day with the photo selected.
    func showPhotoInTrip(_ photoID: UUID, tripID: UUID) {
        openTrip(tripID) { $0.showPhotoInItinerary(photoID) }
    }
    /// Opens a trip as its sidebar row does and, once its workspace has read in, does `then`. Nothing
    /// happens when another trip is chosen meanwhile or the trip does not open within a while.
    /// Unless the trip is already on screen, `then` waits for the opening the trip screen starts when it
    /// appears: the workspace kept from an earlier visit is read in again then, and would undo `then`.
    private func openTrip(_ tripID: UUID, then: @escaping @MainActor (ArchiveStore) -> Void) {
        let shownAlready = navigation == "trips" && selectedTripID == tripID
        let openingsBefore = recallOpeningsStarted
        if selectedTripID != tripID { selectedTripID = tripID; selectedTripAnalysisID = nil }
        navigation = "trips"
        Task { [weak self] in
            for _ in 0..<150 {
                guard let self, self.selectedTripID == tripID, self.navigation == "trips" else { return }
                let opening = self.recallOpening == .opening || self.recallOpening == .checkingRoutes
                if !opening, !self.isBusy, shownAlready || self.recallOpeningsStarted != openingsBefore,
                   let workspace = self.tripWorkspace, workspace.revision.trip.id == tripID,
                   !workspace.isHistorical {
                    then(self); return
                }
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
            }
        }
    }

    func recheckSelectedTripDrivingCandidates() {
        recheckSelectedTripDrivingCandidates(day: nil)
    }

    func recheckSelectedTripDrivingCandidates(day: TripRecallDay?, missingRoadLinesOnly: Bool = false, onNewLines: (([RecallMapLayer], [UUID: Set<RecallDrivingGap>]) -> Void)? = nil,
        onComparison: ((RecallDrivingDayComparison) -> Void)? = nil) {
        guard let session, let workspace = tripWorkspace, let analysis = workspace.analysis,
              selectedTripID == workspace.revision.trip.id, !workspace.isHistorical, !workspace.isAnalysisStale else { return }
        perform(cancellable: true) {
            self.activity = String(localized: "이전 차량 후보 확인 중…")
            let plan = missingRoadLinesOnly
                ? try await session.prepareMissingRoadDrivingRecheck(tripID: workspace.revision.trip.id,
                    revisionID: workspace.revision.id, analysisID: analysis.id)
                : try await session.prepareRecallDrivingRecheck(tripID: workspace.revision.trip.id,
                revisionID: workspace.revision.id, analysisID: analysis.id, day: day)
            guard plan.count > 0 else {
                if let day {
                    let current = try await session.currentDrivingRecheckCoverage(plan: plan, day: day)
                    guard self.session === session, self.selectedTripID == workspace.revision.trip.id,
                          self.tripWorkspace?.analysis?.id == analysis.id else { return }
                    onComparison?(try .init(day: day, before: current, after: current, recalculated: 0))
                }
                self.status = String(localized: "다시 계산할 이전 차량 후보가 없습니다. 검토한 경로와 편집한 이동 단계는 그대로입니다.")
                return
            }
            let tripID = workspace.revision.trip.id
            var before: RecallRouteCoverageSnapshot?
            if let day {
                self.activity = String(localized: "\(String(describing: day.number))일차 · 계산 전 구간 확인 중…")
                before = try await session.currentDrivingRecheckCoverage(plan: plan, day: day)
            }
            self.progressIsDeterminate = true
            var completed = 0, checked = 0, candidates = 0, skipped = 0
            var produced = Set<UUID>()
            var gaps: [UUID: Set<RecallDrivingGap>] = [:]
            do {
                for batch in plan.batches {
                    try Task.checkCancellation()
                    self.activity = String(localized: "차량 후보 다시 계산 중 · 지도 자료별 \(String(describing: completed))/\(String(describing: plan.count))건")
                    let result = try await session.recheckRecallDrivingBatch(batch, plan: plan)
                    checked += result.checked
                    candidates += result.candidates
                    produced.formUnion(result.candidateProposalIDs)
                    for (id, gap) in result.gaps { gaps[id, default: []].insert(gap) }
                    skipped += result.skipped
                    completed += batch.count
                    self.progress = Double(completed) / Double(plan.count)
                }
            } catch {
                if checked > 0, self.session === session {
                    // The current batch rolled back; publish only earlier
                    // commits outside the cancelled operation.
                    _ = try? await Task { try await self.refreshTripWorkspaceIfLoaded() }.value
                }
                throw error
            }
            try await self.refreshTripWorkspaceIfLoaded()
            if self.routingState != nil { self.routingState = try await session.routingSnapshot() }
            self.status = String(localized: "차량 경로 \(String(describing: checked))건 다시 계산 · 후보 \(String(describing: candidates))건 · 미확인 \(String(describing: checked - candidates))건")
            if skipped > 0 { self.status += String(localized: " · 이미 갱신되었거나 자료 확인이 필요한 \(String(describing: skipped))건 건너뜀") }
            if missingRoadLinesOnly, self.session === session, self.selectedTripID == tripID,
               let state = self.recallMapState, state.tripRevisionID == workspace.revision.id, state.analysisID == analysis.id {
                let lines = state.map.layers.filter { layer in
                    layer.roadProposalID.map(produced.contains) == true && layer.mapLineParts.contains { $0.count >= 2 }
                }
                self.status = String(localized: "이번 계산으로 지도에 표시한 차량 경로 후보 \(String(describing: lines.count))개 · 실제 탑승은 미확인")
                let drawable = Set(state.map.layers.compactMap { layer in
                    layer.roadProposalID != nil && layer.mapLineParts.contains { $0.count >= 2 } ? layer.movementID : nil
                })
                let remaining = gaps.filter { !drawable.contains($0.key) }
                if !remaining.isEmpty { self.status += String(localized: " · 재계산 후에도 도로 후보가 없는 구간 \(String(describing: remaining.count))개") }
                onNewLines?(lines, remaining)
            }
            if let day, let before {
                self.activity = String(localized: "\(String(describing: day.number))일차 · 달라진 구간 확인 중…")
                let after = try await session.currentDrivingRecheckCoverage(plan: plan, day: day)
                guard self.session === session, self.selectedTripID == tripID,
                      self.tripWorkspace?.revision.id == workspace.revision.id,
                      self.tripWorkspace?.analysis?.id == analysis.id else { return }
                onComparison?(try .init(day: day, before: before, after: after, recalculated: checked))
            }
        }
    }

    func analyzeSelectedTrip(restrictingTo day: TripRecallDay?, groupCoincidentPhotos: Bool = false, blocksWindow: Bool? = nil) {
        analyzeSelectedTrip(day: day, photoIDs: [], groupCoincidentPhotos: groupCoincidentPhotos, blocksWindow: blocksWindow)
    }
    /// After an edit of some photos' place or time: only the moves into and out of those photos are worked
    /// out again, and every other saved road stays. There is no day with it: a day scope would drop the
    /// rest of that day's roads.
    /// `previousTimes` are the times a retime moved those photos from: the train rides of those days are looked at again too.
    /// The window stays usable meanwhile; the status line shows the run and stops it.
    func analyzeSelectedTrip(usingPhotos photoIDs: Set<UUID>, previousTimes: [Date] = []) {
        guard !photoIDs.isEmpty else { return }
        analyzeSelectedTrip(day: nil, photoIDs: photoIDs, groupCoincidentPhotos: false, blocksWindow: false, previousTimes: previousTimes)
    }
    /// After photos were taken out of the trip or put back, or several days' photos retimed: one pass over
    /// `days` that matches only the moves without a road of the current analysis. Every road the analysis
    /// kept stays, on those days too; an analysis still to be worked out keeps every unchanged road the same way.
    /// `keepsAirports` is false when an edit among the changes put a position on the map: the trip's airports are collected again.
    func recalculateMovesWithoutRoad(on days: [TripRecallDay], keepsAirports: Bool = true) {
        guard !days.isEmpty else { return }
        analyzeSelectedTrip(day: nil, photoIDs: [], groupCoincidentPhotos: false, blocksWindow: false, unroutedOn: days, keepsAirports: keepsAirports)
    }
    private func analyzeSelectedTrip(day: TripRecallDay?, photoIDs: Set<UUID>, groupCoincidentPhotos: Bool, blocksWindow: Bool?,
                                     sendsToPublicServer: Bool = false, previousTimes: [Date] = [], unroutedOn: [TripRecallDay] = [],
                                     keepsAirports: Bool = true) {
        guard let session, let id = selectedTripID else { return }
        let wholeTrip = day == nil && photoIDs.isEmpty && unroutedOn.isEmpty
        backgroundMatching.running?.cancel()
        // Day records are not touched here: writing in the itinerary keeps saving while this runs.
        perform(cancellable: true, blocksWindow: blocksWindow, sparesJournals: true) {
            if !unroutedOn.isEmpty { self.itinerary.recalculatingDays = (id, unroutedOn, keepsAirports) }
            defer { if !unroutedOn.isEmpty { self.itinerary.recalculatingDays = nil } }
            // Every line of the calculation says which of its steps runs, out of those that run this time.
            var steps = RouteCalculationSteps(scope: !photoIDs.isEmpty ? .photo : day != nil || !unroutedOn.isEmpty ? .day : .wholeTrip,
                trip: self.tripTitle(id), readsScenes: self.mayReadScenesNow)
            // The task line is this calculation's: a late count of the one before is not shown on it.
            self.taskRouteRun = steps.run
            if wholeTrip { self.showRouteStep(steps, .analysis) }
            // Photos imported before the positioning error was kept get it now, so a rough guess is not routed.
            // How long each part of the first step took is kept in the log beside the steps' starts.
            let clock = ContinuousClock()
            @MainActor func timed<T>(_ part: String, _ work: () async throws -> T) async rethrows -> T {
                let began = clock.now
                defer { Self.routeStepLog.notice("analysis · \(part, privacy: .public) \((clock.now - began).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))), privacy: .public)") }
                return try await work()
            }
            if wholeTrip {
                _ = try await timed("photo GPS facts") { try await session.recoverPhotoGPSAccuracy(tripID: id) }
                // In-flight screens in cabin photos (read once, on this Mac) say when a clock still showed the departure's zone.
                _ = await timed("flight screens") { try? await session.readFlightScreens(tripID: id) }
                // GPS times are UTC: they settle the clocks of photos that carry no time zone.
                _ = try await timed("time zones") { try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: id) }
            }
            let current = try await timed("workspace") { try await session.tripWorkspace(tripID: id) }
            // The analysis this calculation started on, and the one it works out itself: the train and airport
            // steps look at the changed days only while the trip's last whole pass covers them (`TripWidePass`).
            let startedOn = current.analysis?.id
            var ownAnalysis: UUID?
            if wholeTrip || current.analysis == nil || current.isAnalysisStale {
                self.showRouteStep(steps, .analysis)
                ownAnalysis = try await timed("moves") {
                    try await session.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections,
                        // Some photos' edit keeps every road but the moves into and out of those photos; a day
                        // scope with them would drop the rest of that day's roads, and the core refuses both.
                        // Photos taken out or put back keep every road whose move is unchanged.
                        preservingUnchangedRoadsOutside: photoIDs.isEmpty ? day : nil, groupCoincidentPhotos: groupCoincidentPhotos,
                        recalculatingPhotos: photoIDs, carryingUnchangedRoads: !unroutedOn.isEmpty)
                }.id
            } else { steps.skip(.analysis) }
            // Whether photos wait to be read is known once the moves are, so the count of steps holds from here.
            if steps.position(of: .scenes) != nil, ((try? await session.photosToReadForMoves(tripID: id)) ?? []).isEmpty {
                steps.skip(.scenes)
            }
            let analyzed = steps
            // The analysis this calculation's roads are matched on: one worked out by a change made meanwhile leaves them stale.
            let routedOn = ownAnalysis ?? startedOn
            // A day whose analysis is current goes straight on to its roads.
            if steps.position(of: .analysis) == nil {
                self.showRouteStep(steps, .regionalRoads)
            }
            self.selectedTripAnalysisID = nil
            try await self.reloadSnapshot(session)
            try await self.refreshTripWorkspaceIfLoaded()
            self.selectedTripCandidateID = nil
            // Matching hops to streets and railways can take minutes. For the whole trip it runs behind
            // the screen, which stays usable; one line at the bottom shows how far it has got.
            let refine: @MainActor () async throws -> Void = {
                var steps = analyzed
                // The place store, and the trip's days a landmark visit stays within, are known before the
                // first step is shown, so the count of steps holds through the run.
                let access = await OfflinePlaceStoreOpener.shared.access(within: OfflineStoreAccess.patience)
                self.noteStoreBlock(access.block)
                // The store file, which alone holds stops and lines: the rides, bus lines and photo scenes read it.
                let places = access.store
                // The place names, landmarks and airports come from the store file too, or, without it and
                // with no drive to wait for, from the hosted place pack. What the pack is asked for is
                // fetched from now on, beside the road work below, and waited for at the place-name step.
                // A host that cannot be reached shows nothing: what the library kept stays as it is.
                let placeSource = PlaceStoreSource.current(access)
                async let placesFetched = placeSource.prepared(for: id, in: session)
                // After photos taken out or put back: only the moves of those days that have no road now.
                let unrouted: Set<UUID>? = unroutedOn.isEmpty ? nil : try await session.movesWithoutRoad(tripID: id, on: unroutedOn)
                let knownDays = self.tripWorkspace?.revision.trip.id == id ? (self.recallChronology?.days.map(\.interval) ?? []) : []
                if !placeSource.answers { steps.skip(.placeNames) }
                if !placeSource.answers || knownDays.isEmpty { steps.skip(.landmarks) }
                var osmFailures = 0
                // Map areas the trip still lacks: streets around short hops, railways and main roads around longer ones.
                // The offline map answers those it holds, the hosted road pack those it holds; the public server, when allowed, the rest.
                if wholeTrip {
                    let current = steps
                    // The public server only when the owner agreed to it for this run (`answerPublicServerAsk`).
                    let source = await self.mapSource(ownerAsked: sendsToPublicServer).forRun(ownerAgreedToSend: sendsToPublicServer)
                    let doing: String? = source.store != nil ? String(localized: "오프라인 지도에서 도로·철도 자료 꺼내는 중")
                        : source.allowsPublicServer || source.pack != nil ? nil : String(localized: "보관함에 있는 지도로 찾는 중")
                    self.showRouteStep(current, .mapData, doing: doing)
                    let fetched = try await session.fetchOpenStreetMapAreas(tripID: id, source: source) { done, total in
                        Task { @MainActor in
                            guard total > 0 else { return }
                            self.showRouteStep(current, .mapData, doing: doing, done: min(done + 1, total), total: total, reported: true)
                        }
                    }
                    // Areas left out because the public server is turned off are not failures: their hops are drawn unconfirmed.
                    osmFailures = source.allowsPublicServer ? fetched.failed : 0
                } else if case let source = await self.mapSource().withoutPublicServer(), source.answersWithoutPublicServer {
                    // A day or some photos: only what the offline map and the hosted road pack hold around those
                    // moves, never the public server. Optional: the routes are worked out with whatever is kept.
                    self.showRouteStep(steps, .regionalRoads, doing: source.store != nil ? String(localized: "오프라인 지도에서 지도 자료 꺼내는 중")
                        : String(localized: "도로 지도 받는 중"))
                    do {
                        _ = try await session.fetchOpenStreetMapAreas(tripID: id, restrictingTo: photoIDs.isEmpty ? day : nil,
                            usingPhotos: photoIDs, movements: unrouted, source: source)
                    } catch is CancellationError { throw CancellationError() } catch {}
                }
                let routing = try await session.routingSnapshot()
                self.routingState = routing
                self.showRouteStep(steps, .regionalRoads)
                // The photos' scope already selects the intervals those photos are on; it is not combined with a day.
                let plan = try await session.prepareRegionalRecallRoadRouting(tripID: id,
                    preferredDatasetID: self.routeDatasetID, restrictingTo: photoIDs.isEmpty ? day : nil, usingPhotos: photoIDs, movements: unrouted)
                // What the photos at either end of every move show (inside a train, a car, a plane…), read
                // once by the local model and kept; only photos not read before go to the model, and only
                // with 사진 장면 읽기 on in Settings and without memory pressure. The routes come first: the
                // model reads behind every step below and none of them waits for it; what it finds is used
                // at the end, for the moves of the photos it read alone (and for the train and received-
                // photo questions it answers). Only when the step was counted: reading turned on meanwhile
                // waits for the next calculation.
                var readsScenes = self.mayReadScenesNow
                let wanted = steps.position(of: .scenes) != nil && readsScenes ? (try? await session.photosToReadForMoves(tripID: id)) ?? [] : []
                if wanted.isEmpty { steps.skip(.scenes) }
                let sceneSteps = steps, sceneGate = RouteStepGate()
                let sceneDays = self.tripWorkspace?.revision.trip.id == id ? self.recallChronology?.days ?? [] : []
                async let sceneRun = wanted.isEmpty ? nil : session.readPhotoScenesKeepingOutcomes(wanted, tripID: id,
                    days: sceneDays, places: places, ask: Self.sceneReader) { done, total in
                    Task { @MainActor in
                        // Shown once the routes are done, so the steps never take turns on the line.
                        sceneGate.last = (min(done + 1, total), total)
                        if sceneGate.open { self.showRouteStep(sceneSteps, .scenes, done: min(done + 1, total), total: total, reported: true) }
                    }
                }
                // Matches the hops of `plan` to streets, source by source, on `step` of the line.
                @MainActor func matchRoads(_ plan: RecallRegionalRoadRoutingPlan, on step: RouteCalculationSteps.Step, of steps: RouteCalculationSteps,
                                doing: String? = nil) async throws {
                    let assignments = plan.assignments
                    var pending = Set(assignments.map { $0.task.id })
                    let assignedSources = Set(assignments.flatMap(\.datasetIDs))
                    let sourceOrder = plan.datasetOrder.filter { assignedSources.contains($0) }
                    let totalAttempts = max(1, assignments.reduce(0) { $0 + $1.datasetIDs.count })
                    var completedAttempts = 0
                    let clock = ContinuousClock()
                    var nextMapRefresh = clock.now.advanced(by: .seconds(5))
                    for datasetID in sourceOrder {
                        let scheduled = assignments.filter { $0.datasetIDs.contains(datasetID) }
                        let requests = scheduled.filter { pending.contains($0.task.id) }.map(\.task)
                        // A successful earlier source can satisfy a task before this source is reached.
                        completedAttempts += scheduled.count - requests.count
                        // The most hops the library takes a call: hops of different moves are matched at once, so
                        // every worker has a hop in each fork-join instead of waiting behind the slowest.
                        let batch = LibrarySession.roadBatchLimit
                        for offset in stride(from: 0, to: requests.count, by: batch) {
                            try Task.checkCancellation()
                            let end = min(offset + batch, requests.count)
                            self.showRouteStep(steps, step, doing: doing, done: completedAttempts, total: totalAttempts)
                            let slice = Array(requests[offset..<end])
                            // A hop whose mode the owner saved meanwhile comes back without its old tasks.
                            let proposals = try await session.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: slice)
                            for proposal in proposals {
                                guard let task = slice.first(where: { $0.movementID == proposal.movementID && $0.mode == proposal.mode }) else { continue }
                                if proposal.unknownReason == nil,
                                   proposal.options.contains(where: { $0.path.feasibleUnderProfile == true }),
                                   routing.review(for: proposal.id) == nil || routing.review(for: proposal.id)?.pathID != nil {
                                    pending.remove(task.id)
                                }
                            }
                            completedAttempts += end - offset
                            // A snapshot rebuild reads the whole trip, not just the batch.
                            // Keep progress live and leave time for routing between map updates.
                            if clock.now >= nextMapRefresh, completedAttempts < totalAttempts, !pending.isEmpty {
                                let began = clock.now
                                try await self.refreshRecallMapIfLoaded()
                                // The refresh reads the whole trip: wait at least four times as long as it took, so
                                // the map's progress never costs more than a fifth of the time spent matching roads.
                                nextMapRefresh = clock.now.advanced(by: max(.seconds(5), (clock.now - began) * 4))
                            }
                        }
                    }
                }
                try await matchRoads(plan, on: .regionalRoads, of: steps)
                // Received photos are placed without the model here; it is asked once the routes are drawn.
                try await self.estimateReceivedPhotos(tripID: id, wholeTrip: wholeTrip, readsScenes: false, steps: steps)
                // The new analysis left the roads of the owner's walks, drives and rides behind; they are found again here.
                let owned = steps
                self.showRouteStep(owned, .ownerRoads)
                _ = try await session.proposeMissingOwnerRoads(tripID: id, pullingFrom: await Self.mapDataSource().store) { done, total in
                    Task { @MainActor in self.showRouteStep(owned, .ownerRoads, done: done, total: total, reported: true) }
                }
                // The trip's journeys, each navigated from anchor to anchor on this Mac and cut back into
                // its hops: where a journey has a confident road, that road is drawn before the ones
                // matched hop by hop above. Taken a journey at a time, so the library stays free between.
                // After the received photos are placed: placing them can analyse the trip again, and the
                // journeys belong to the analysis they were planned over. Only when the whole trip is
                // computed: a recalculation of one day or one photo keeps the slices of every unchanged hop
                // (they go along with the new analysis) and does not wait for the whole trip to be matched.
                // Nothing is matched again when the journeys' inputs are those of the roads already saved.
                @MainActor func drawJourneys(on step: RouteCalculationSteps.Step, of steps: RouteCalculationSteps, doing: String? = nil) async throws -> Bool {
                    guard wholeTrip, let journeys = try await session.beginRouteFirstRoads(tripID: id) else { return false }
                    self.showRouteStep(steps, step, doing: doing)
                    do {
                        while true {
                            try Task.checkCancellation()
                            let advanced = try await session.advanceRouteFirstRoads(journeys)
                            if advanced.summary != nil { break }
                            self.showRouteStep(steps, step, doing: doing, done: advanced.done, total: advanced.total)
                        }
                    } catch { await session.endRouteFirstRoads(journeys); throw error }
                    return true
                }
                if try await !drawJourneys(on: .routeFirst, of: steps) { steps.skip(.routeFirst) }
                // Also after one photo's position was corrected: the new analysis has no train lines of its own yet.
                do {
                    // The place store (resolved above) names each ride's line; without it a ride keeps the name it had.
                    // A visit never spans two of the trip's days, which follow the photos' own dates: until
                    // they are known the landmarks are left as the last calculation found them.
                    let days = self.tripWorkspace?.revision.trip.id == id ? (self.recallChronology?.days.map(\.interval) ?? []) : []
                    if days.isEmpty { steps.skip(.landmarks) }
                    let current = steps
                    self.showRouteStep(current, .railLines)
                    // A day or some photos: the days they are on (and, for a retime, came from), or the whole trip
                    // when those are not known.
                    let shown = self.tripWorkspace?.revision.trip.id == id ? self.tripWorkspace : nil
                    let changedDays: [TripRecallDay]? = wholeTrip ? nil : day.map { [$0] } ?? (unroutedOn.isEmpty ? nil : unroutedOn) ?? shown.flatMap { workspace in
                        let times = workspace.photos.filter { photoIDs.contains($0.id) }.compactMap(\.time) + previousTimes
                        let days = ((try? self.recallDays(for: workspace)) ?? []).filter { day in times.contains(where: day.contains) }
                        return days.isEmpty ? nil : days
                    }
                    // The other days' rides went along with their unchanged moves (`carryRecallRailLines`) only when
                    // the trip's last whole pass covers this analysis; else every ride and airport is looked for now.
                    let ridesOn = shown?.analysis?.id
                    let pass = self.itinerary.tripWidePasses[id]
                    let scope = TripWidePass.scope(pass, wholeTrip: wholeTrip, startedOn: startedOn, analyzed: ownAnalysis,
                        ridesOn: ridesOn, days: changedDays, keepsAirports: !unroutedOn.isEmpty && keepsAirports)
                    let affected = scope.rideDays
                    let rideMoves = affected.flatMap { days in shown?.analysis.map { LibrarySession.movementIDs(of: $0, overlapping: days) } }
                    // The model's questions about a ride's photos wait for the photo reading below.
                    _ = try await session.inferRecallRailLines(tripID: id, scene: nil,
                        days: self.tripWorkspace?.revision.trip.id == id ? self.recallChronology?.days ?? [] : [], places: places,
                        moves: rideMoves) { done, total in
                        Task { @MainActor in self.showRouteStep(current, .railLines, done: done, total: total, reported: true) }
                    }
                    // A road hop a Timeline bus segment covers is named by the bus line along its road.
                    _ = try await session.inferRecallBusLabels(tripID: id, places: places)
                    // The coded aerodromes around the trip, and the names of its photo spots and stays, so
                    // its airports, flights and places are named without the store.
                    var named = PlaceStoreSource.Prepared(store: places, complete: places != nil)
                    if placeSource.answers {
                        let naming = steps
                        // From the hosted place pack, the line says so while what the questions read is still coming.
                        self.showRouteStep(naming, .placeNames, doing: placeSource.pack != nil ? String(localized: "장소 이름 받는 중") : nil)
                        // A day or some photos: only the estimated positions of the affected days' photos are named
                        // again; every other spot keeps the name it has.
                        let times = Dictionary((shown?.photos ?? []).compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
                        let estimated = shown == nil ? [] : self.photoEstimates.filter { entry in
                            guard let changedDays else { return true }
                            return times[entry.key].map { time in changedDays.contains { $0.contains(time) } } == true
                        }.map(\.value)
                        // The fetch started with the calculation is done or given up by now; the trip as it stands
                        // (photos placed meanwhile, estimated positions) may ask a little more, fetched here.
                        do { _ = try await placesFetched } catch is CancellationError { throw CancellationError() } catch {}
                        named = try await placeSource.prepared(for: id, in: session, extra: estimated)
                        if placeSource.pack != nil { self.showRouteStep(naming, .placeNames) }
                        // Photos only taken out (or retimed) add no position: the airports collected for the trip hold.
                        // Any other change, or a trip whose last whole pass did not reach here, collects them again.
                        if scope.collectsAirports { _ = try await session.collectOfflineAirports(tripID: id, places: named.store) }
                        _ = try await session.nameOfflinePlaces(tripID: id, places: named.store, extra: estimated) { done, total in
                            Task { @MainActor in self.showRouteStep(naming, .placeNames, done: done, total: total, reported: true) }
                        }
                        self.loadOfflinePlaceNames()
                    }
                    // Every ride of this analysis is looked for now, and the airports hold unless they could not be
                    // collected (no store, or a pack that could not be fetched whole); only while the library's
                    // analysis is still that one (the train step writes nothing else).
                    if let ridesOn, case let now = try await session.tripWorkspace(tripID: id), now.analysis?.id == ridesOn, !now.isAnalysisStale {
                        self.itinerary.tripWidePasses[id] = TripWidePass(analysisID: ridesOn,
                            airportsHold: !scope.collectsAirports || (named.store != nil && named.complete))
                    }
                    // The landmarks the photos were taken at; without the store, worked out again from the
                    // landmarks kept last time.
                    if !days.isEmpty {
                        let found = steps
                        // Shown whenever it was counted at the start, also when a pack could give nothing this time.
                        if placeSource.answers { self.showRouteStep(found, .landmarks) }
                        _ = try await session.recognizeLandmarkVisits(tripID: id, places: named.store, days: days) { done, total in
                            Task { @MainActor in self.showRouteStep(found, .landmarks, done: done, total: total, reported: true) }
                        }
                    }
                    // The place pack's kept chunks go back to their cap once nothing of this run reads them.
                    if let pack = placeSource.pack { Task.detached(priority: .utility) { pack.prune() } }
                }
                try await self.refreshTripWorkspaceIfLoaded()
                self.routingState = try await session.routingSnapshot()
                // The routes are drawn. Now the photo reading: once it is done, only the moves of the photos
                // it found something in are matched again, and the questions that wait for the model are asked.
                if !wanted.isEmpty {
                    sceneGate.open = true
                    self.showRouteStep(sceneSteps, .scenes, done: sceneGate.last?.done ?? 0, total: sceneGate.last?.total ?? wanted.count)
                }
                // A model that stopped answering, or a reading that failed, is not asked again below; the
                // routes already drawn stand.
                do { if try await sceneRun?.stalled == true { readsScenes = false } }
                catch is CancellationError { throw CancellationError() }
                catch {
                    Self.routeLog.error("photo scene reading after the routes failed: \(error.localizedDescription, privacy: .public)")
                    readsScenes = false
                }
                // Every scene kept until now is in this calculation's train check: the whole trip's above, and the
                // photos read in it just below. The idle reading takes in only those read after this.
                let scenesTakenIn = Date()
                let seen = wanted.isEmpty ? [] : Set(try await session.photoScenes(ids: Set(wanted)).filter { !$0.value.isEmpty && $0.value != "other" }.keys)
                var reanalyzed = false, reanalyzedTo: UUID?
                if readsScenes, wholeTrip {
                    let before = try await session.tripWorkspace(tripID: id).analysis?.id
                    // Counted once already, at its place among the routes: here its line carries no number.
                    var late = sceneSteps
                    late.skip(.receivedPhotos)
                    try await self.estimateReceivedPhotos(tripID: id, wholeTrip: wholeTrip, readsScenes: true, steps: late)
                    // Placing a received photo analysed the trip again: its roads and journeys follow the new analysis.
                    if let after = try await session.tripWorkspace(tripID: id).analysis?.id, after != before {
                        reanalyzed = true
                        reanalyzedTo = after
                        _ = try await session.proposeMissingOwnerRoads(tripID: id, pullingFrom: await Self.mapDataSource().store)
                        _ = try await drawJourneys(on: .scenes, of: sceneSteps, doing: String(localized: "받은 사진을 넣은 여정 다시 맞추는 중"))
                    }
                }
                // What a read photo says changes a road only through the ride it shows: the hops those photos
                // were taken at or during are looked at again for a train, and nothing else is matched anew. A trip
                // analysed again for a received photo has new hops, and all of them are looked at.
                if !seen.isEmpty || reanalyzed {
                    self.showRouteStep(sceneSteps, .scenes, doing: String(localized: "읽은 사진의 이동 다시 찾는 중"))
                    _ = try await session.inferRecallRailLines(tripID: id, scene: readsScenes ? Self.sceneReader : nil,
                        days: self.tripWorkspace?.revision.trip.id == id ? self.recallChronology?.days ?? [] : [], places: places,
                        touching: reanalyzed ? nil : seen)
                    // Every ride of the new analysis was looked for again.
                    if let reanalyzedTo, let pass = self.itinerary.tripWidePasses[id],
                       case let now = try await session.tripWorkspace(tripID: id), now.analysis?.id == reanalyzedTo, !now.isAnalysisStale {
                        self.itinerary.tripWidePasses[id] = TripWidePass(analysisID: reanalyzedTo, airportsHold: pass.airportsHold)
                    }
                }
                Self.markScenesTakenIn(tripID: id, at: scenesTakenIn)
                if !wanted.isEmpty {
                    try await self.refreshTripWorkspaceIfLoaded()
                    self.routingState = try await session.routingSnapshot()
                }
                // Moves left on a straight line for want of a map: the size of fetching their areas is offered once.
                let lacksMaps = osmFailures > 0 || !plan.missingNetworkMovementIDs.isEmpty
                if !photoIDs.isEmpty, let live = self.tripWorkspace {
                    var seen = Set<UUID>()
                    let rows = photoIDs.flatMap { PhotoRouteUsage(photoID: $0, in: live).intervals }.filter { seen.insert($0.id).inserted }
                    let gaps = rows.filter { $0.kind == .gap }.count
                    self.status = String(localized: "고친 사진의 경로를 다시 찾았습니다")
                    if gaps > 0 { self.status += String(localized: " · 미확인 연결 \(String(describing: gaps))곳") }
                } else if let day {
                    self.status = String(localized: "\(String(describing: day.number))일차 경로를 다시 찾았습니다")
                } else if !unroutedOn.isEmpty {
                    self.status = String(localized: "\(String(describing: unroutedOn.map { String(localized: "\($0.number)일차") }.joined(separator: "·"))) 경로를 다시 찾았습니다")
                } else {
                    self.status = String(localized: "경로를 다시 찾았습니다")
                    if osmFailures > 0 { self.status += String(localized: " · 지도 \(String(describing: osmFailures))곳은 받지 못했습니다") }
                    if !plan.warnings.isEmpty { self.status += String(localized: " · 읽지 못한 지도 \(String(describing: plan.warnings.count))곳은 빼고 그렸습니다") }
                }
                if !plan.missingNetworkMovementIDs.isEmpty { self.status += String(localized: " · 지도가 없는 이동 \(String(describing: plan.missingNetworkMovementIDs.count))곳") }
                if lacksMaps { self.offerMapDataOnce(tripID: id) }
            }
            if wholeTrip { self.startRouteRefinement(refine) }
            else {
                // A day or some photos: the new analysis already stands. A road step that cannot run (no map, a
                // lookup that fails) leaves its moves as faint 미확인 connections without an error: the owner's
                // place is kept, and the map shows what was found.
                do { try await refine() }
                catch is CancellationError { throw CancellationError() }
                catch {
                    Self.routeLog.error("road step after a partial recalculation failed: \(error.localizedDescription, privacy: .public)")
                    try? await self.refreshTripWorkspaceIfLoaded()
                }
                // A time or place edit written meanwhile left the analysis stale, or newer work replaced it: the next
                // road batch was refused, or the moves to match were not found at all. These days or photos are worked
                // out again after that change, in the pass it queues, instead of staying unconfirmed. Only on such a
                // change, so a step that fails on its own is not tried again and again.
                if self.session === session, self.selectedTripID == id, let now = try? await session.tripWorkspace(tripID: id),
                   now.isAnalysisStale || now.analysis?.id != routedOn {
                    if !photoIDs.isEmpty { self.recalculateSoon(photos: photoIDs, previousTimes: previousTimes, tripID: id) }
                    else {
                        if !keepsAirports { self.itinerary.queuedPassAddsPositions = true }
                        self.recalculateSoon(day.map { [$0] } ?? unroutedOn, tripID: id)
                    }
                }
            }
        }
    }
    func openRecallRoadCandidate(_ proposalID: UUID) {
        guard let session else { return }
        perform {
            let routing = try await session.routingSnapshot()
            guard let proposal = routing.proposals.first(where: { $0.id == proposalID }) else { return }
            self.routingState = routing; self.routeTripID = proposal.tripID
            self.routeWorkspace = try await session.tripWorkspace(tripID: proposal.tripID)
            self.routeMovementID = proposal.movementID; self.routeDatasetID = proposal.datasetID
            self.routeProposalID = proposal.id; self.routeMode = proposal.mode; self.routeRadius = proposal.maximumSnapDistance
            // Input selection belongs to the movement; a saved proposal can additionally retain raw-track waypoints.
            // Match loadRouting's input scope so opening the workbench does not clear the selected result.
            self.routeIncludedIDs = self.routeInputIDs(for: proposal)
            self.routeOptionID = routing.review(for: proposal.id)?.pathID ??
                proposal.options.first(where: { $0.path.feasibleUnderProfile == true })?.id ?? proposal.options.first?.id
            self.routeReason = ""; self.routeReviewSource = "road"; self.navigation = "routes"
        }
    }
    func selectTripCandidate(_ id: UUID, pointIDs: [UUID], start: Date) {
        selectedTripCandidateID = id
        selectedObservationID = pointIDs.first
        let nearest = tripWorkspace?.photos.compactMap { photo -> (UUID, Double)? in
            photo.time.map { (photo.photoID, abs($0.timeIntervalSince(start))) }
        }.min { $0.1 < $1.1 }
        selectedPhotoID = nearest.flatMap { $0.1 <= 900 ? $0.0 : nil }
    }
    func selectTripObservation(_ id: UUID) {
        guard let workspace = tripWorkspace, let point = workspace.observations.first(where: { $0.id == id }) else { return }
        if let visit = workspace.analysis?.visits.first(where: { $0.pointIDs.contains(id) }) {
            selectTripCandidate(visit.id, pointIDs: [id], start: point.timestamp)
        } else if let movement = workspace.analysis?.movements.first(where: { $0.pointIDs.contains(id) }) {
            selectTripCandidate(movement.id, pointIDs: [id], start: point.timestamp)
        } else { selectedObservationID = id; selectedTripCandidateID = nil }
    }
}

/// Holds a step's latest count back until the step before it is done.
@MainActor private final class RouteStepGate {
    var open = false
    var last: (done: Int, total: Int)?
}
