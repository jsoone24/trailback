import AppKit
import Foundation
import JourneyCore

/// While the app is otherwise idle, the local model reads the scenes of the open trip's remaining
/// photos, a few at a time, so moves, searches and place clues can use them, and then whether each
/// guessed landmark's photos show it. It starts when a trip opens and again after each route search,
/// never runs during other work, stops when the trip changes, and runs only while 사진 장면 읽기 is on
/// in Settings (off on a new install).
extension ArchiveStore {
    static let backgroundScenesKey = LocalAIFeature.sceneReading.defaultsKey
    /// Off until the owner turns it on in Settings; an installed model alone reads nothing.
    var readsScenesInBackground: Bool { LocalAIFeature.sceneReading.isOn() }
    /// Automatic reading waits while this Mac is short of memory; nothing is unloaded or closed for it.
    var memoryAllowsAutomaticAI: Bool { !AIResourceExecutionMode.automatic.shouldCancel(for: AIHostResources.current().pressure) }
    var mayReadScenesNow: Bool { readsScenesInBackground && memoryAllowsAutomaticAI }
    /// Whether the model reads on its own while the app is idle: 쉴 때 사진 읽기, beside 경로 다시 찾기 (off by default).
    var readsWhenIdle: Bool { readsScenesInBackground && LocalAIFeature.idleReading.isOn() }
    /// 쉴 때 사진 읽기 from the toolbar: on also allows the model at all (사진 장면 읽기); off stops only the idle reading.
    /// Turning it on says once on the status line when that also turned 사진 장면 읽기 on, and when the
    /// local model cannot read (Ollama not running, or no image-reading model), instead of doing nothing.
    func setReadsWhenIdle(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: LocalAIFeature.idleReading.defaultsKey)
        guard on else { stopBackgroundSceneReading(); return }
        let turnedOnScenes = !readsScenesInBackground
        UserDefaults.standard.set(true, forKey: LocalAIFeature.sceneReading.defaultsKey)
        resumeBackgroundSceneReading()
        if let notice = Self.idleReadingNotice(turnedOnSceneReading: turnedOnScenes, model: .ready) { status = notice }
        Task { [weak self] in
            let model: IdleReadingModel
            do { _ = try await LocalPhotoPlaceJudge.visionModel(); model = .ready }
            catch LocalPhotoPlaceJudge.JudgeError.noVisionModel { model = .missing }
            catch { model = .notRunning }
            // Only while the switch is still on; nothing more is said when the model is there.
            guard model != .ready, let self, self.readsWhenIdle,
                  let notice = Self.idleReadingNotice(turnedOnSceneReading: turnedOnScenes, model: model) else { return }
            self.status = notice
        }
    }
    /// Whether the local model can read photos, as found when 쉴 때 사진 읽기 is turned on.
    enum IdleReadingModel: Equatable { case ready, notRunning, missing }
    /// The one status line for turning 쉴 때 사진 읽기 on: why the model cannot read, and that 사진 장면
    /// 읽기 in Settings was turned on with it. Nil when there is nothing to say.
    static func idleReadingNotice(turnedOnSceneReading: Bool, model: IdleReadingModel) -> String? {
        let scenes = turnedOnSceneReading ? String(localized: "설정의 '사진 장면 읽기'도 함께 켰습니다") : nil
        let problem: String? = switch model {
        case .ready: nil
        case .notRunning: String(localized: "로컬 모델(Ollama)이 실행 중이 아니라 사진을 읽지 못합니다")
        case .missing: String(localized: "이 Mac에 사진을 읽을 \(String(describing: LocalPhotoPlaceJudge.defaultModel)) 모델이 없어 사진을 읽지 못합니다")
        }
        let parts = [problem, scenes].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// Every question to the local model: sent only while 사진 장면 읽기 is on, so once the owner turns it
    /// off the rest of a run is not sent (a request never sent is simply tried another time). `model` is
    /// one `visionModel()` resolved; without it each question resolves it again.
    nonisolated static func askModelIfStillOn(_ model: String? = nil) -> LocalAIAsker { LocalAIAsk.whileOn(.sceneReading, model: model) }

    /// How often a reading that found Ollama not running asks again: one loopback request a minute.
    static let ollamaRecheckSeconds = 60

    func startBackgroundSceneReading() {
        sceneReading?.cancel()
        staleSceneReading?.cancel()
        refreshPhotoDoubts()
        startBackgroundLandmarkRecognition()
        guard readsWhenIdle, !sceneReadingPaused, let session, let tripID = tripWorkspace?.revision.trip.id else { sceneActivity = ""; return }
        let readPlaces = readPlaceStore
        let scenes = Task { [weak self] in
            defer { if !Task.isCancelled, self?.tripWorkspace?.revision.trip.id == tripID { self?.sceneActivity = "" } }
            // The trip opens first: its reads go ahead of this one on the library.
            _ = await self?.ownerWork.idle(of: [.tripOpening], background: true)
            // The current trip's photos are the ones on screen; an older analysis on screen has its own.
            guard let workspace = self?.tripWorkspace, workspace.revision.trip.id == tripID else { return }
            let unread = workspace.isHistorical ? try? await session.unreadScenePhotos(tripID: tripID)
                : try? await session.unreadScenePhotos(among: workspace.photos)
            let ids = unread ?? []
            // Guessed landmarks are only those of the analysis on screen.
            guard !ids.isEmpty || !workspace.isHistorical else { return }
            // gemma4:12b, or the model the owner picked in Settings. Nothing else is used silently.
            var resolved: String?
            while resolved == nil {
                do { resolved = try await LocalPhotoPlaceJudge.visionModel() }
                catch LocalPhotoPlaceJudge.JudgeError.noVisionModel {
                    // Said once there are scenes to read, not after every route search.
                    if !ids.isEmpty, self?.tripWorkspace?.revision.trip.id == tripID {
                        self?.status = String(localized: "사진 장면은 읽지 않습니다 · 이 Mac에 \(String(describing: LocalPhotoPlaceJudge.defaultModel)) 모델이 없습니다. 설정에서 다른 모델을 고를 수 있습니다.")
                    }
                    return
                } catch {
                    // Ollama is not running on this Mac: look again in a minute, so reading starts by itself
                    // once the owner opens it, for as long as reading stays on and this trip stays open.
                    try? await Task.sleep(for: .seconds(Self.ollamaRecheckSeconds))
                    guard !Task.isCancelled, self?.tripWorkspace?.revision.trip.id == tripID else { return }
                }
            }
            guard let model = resolved else { return }
            let days = self?.recallChronology?.days ?? []
            var places: OfflinePlaceStore?
            if !ids.isEmpty {
                let access = await readPlaces()
                self?.noteIdleStoreBlock(access.block)
                // A drive that has not answered yet: a scene read now would be kept without its place context.
                // Nothing is read; the asking again that noting the block starts reads them once it has answered.
                if access.block == .pending { return }
                places = access.store
            }
            var index = 0, unanswered = 0
            while index < ids.count, !Task.isCancelled {
                // Yield to anything the owner started: route matching, imports, saving.
                guard await self?.ownerWork.idle(of: OwnerWork.taskOrMatching, background: true) == true,
                      let self, self.tripWorkspace?.revision.trip.id == tripID else { return }
                if !self.memoryAllowsAutomaticAI {
                    self.sceneActivity = String(localized: "메모리가 부족해 사진 장면 읽기를 잠시 멈췄습니다")
                    try? await Task.sleep(for: .seconds(30)); continue
                }
                let batch = Array(ids[index..<min(index + 8, ids.count)])
                self.sceneActivity = String(localized: "로컬 모델로 사진을 읽고 장소·이동 정보를 파악하는 중 · \(String(describing: index))/\(String(describing: ids.count))")
                guard let result = try? await session.readPhotoScenesKeepingOutcomes(batch, tripID: tripID, days: days, places: places,
                    ask: Self.askModelIfStillOn(model)) else { await self.applyNewScenes(session, tripID: tripID, force: true); return }
                unanswered += result.unanswered
                if unanswered > 0, self.tripWorkspace?.revision.trip.id == tripID {
                    self.status = String(localized: "사진 장면 \(String(describing: unanswered))장은 결과 미확인 · 자동으로 다시 보내지 않습니다. 설정에서 다시 읽을 수 있습니다.")
                }
                if result.stalled {   // the model stopped answering: the rest stay unread for another time
                    if self.tripWorkspace?.revision.trip.id == tripID {
                        self.status = String(localized: "로컬 모델이 응답하지 않아 사진 장면 읽기를 멈췄습니다 · \(String(describing: unanswered))장은 결과 미확인. 설정에서 다시 읽을 수 있습니다.")
                    }
                    // What was read before it stopped still counts.
                    await self.applyNewScenes(session, tripID: tripID, force: true)
                    return
                }
                if result.read == 0, result.unanswered == 0 {   // no local model running: what was read before still counts
                    await self.applyNewScenes(session, tripID: tripID, force: true); return
                }
                index += batch.count
                await self.applyNewScenes(session, tripID: tripID, force: false)
            }
            guard !Task.isCancelled, !workspace.isHistorical else { return }
            // Also the scenes read before this run that the routes have not taken in yet.
            await self?.applyNewScenes(session, tripID: tripID, force: true)
            await self?.checkLandmarksWhenIdle(session, tripID: tripID, model: model)
        }
        // Then, with the scenes done, the readings that use the computed context.
        sceneReading = Task { [weak self] in
            await withTaskCancellationHandler { await scenes.value } onCancel: { scenes.cancel() }
            await self?.readWithContext(session: session, tripID: tripID)
        }
        // The text in unplaced photos after all of that: one local model at a time.
        startBackgroundSignReading()
        // Last, the scenes read under an older question, asked again with their context.
        let reading = sceneReading, signs = signReading
        staleSceneReading = Task { [weak self] in
            await reading?.value; await signs?.value
            await self?.rereadStaleScenesWhenIdle(session: session, tripID: tripID)
        }
    }

    /// How many scenes are asked again in one go; the idle and memory waits come between two of them.
    static let staleSceneBatch = 12

    /// Scenes read under an older question are asked again with what the app computed around each photo,
    /// the photos that decide the trip's moves first (`staleScenePhotos`), until none is left: a batch at
    /// a time, only while nothing else runs, stopping when the trip changes, the switch goes off, the
    /// model stalls or no model answers, and not at all while no place store resolves (so on a Mac whose
    /// place data is not connected no scene is asked again). A scene whose new answer is lost keeps its
    /// old one. The new scenes reach their hops every few minutes and at the end (`applyNewScenes`). The loop is `LibrarySession.rereadStaleScenes`.
    private func rereadStaleScenesWhenIdle(session: LibrarySession, tripID: UUID) async {
        guard !Task.isCancelled, mayReadScenesNow, readsWhenIdle, let workspace = tripWorkspace, workspace.revision.trip.id == tripID,
              !workspace.isHistorical, let days = recallChronology?.days, !days.isEmpty,
              let first = try? await session.staleScenePhotos(workspace: workspace, limit: 1), !first.isEmpty,
              await ownerWork.idle(of: OwnerWork.taskOrMatching, background: true),
              let model = try? await LocalPhotoPlaceJudge.visionModel(),
              // Without the place store (an unmounted drive) the question would carry no place facts, and a scene
              // asked that way is stamped current and never asked again: it waits for the next open of the trip.
              let places = await Self.placeStore() else { return }
        // Only the run that is still current may clear the line: a cancelled one leaves it to its successor.
        defer { if !Task.isCancelled, tripWorkspace?.revision.trip.id == tripID { sceneActivity = "" } }
        _ = try? await session.rereadStaleScenes(workspace: workspace, days: days, places: places, batch: Self.staleSceneBatch,
            ask: Self.askModelIfStillOn(model),
            proceed: { @MainActor [weak self] in
                // The scenes asked again so far reach their hops every few minutes, not only at the end.
                await self?.applyNewScenes(session, tripID: tripID, force: false)
                // The line is blank while the run waits for idle or for memory.
                self?.sceneActivity = ""
                return await self?.waitToAskModel(tripID: tripID) == true
            },
            progress: { [weak self] done, total in
                Task { @MainActor [weak self] in
                    guard let self, self.tripWorkspace?.revision.trip.id == tripID else { return }
                    self.sceneActivity = String(localized: "로컬 모델로 사진을 다시 읽고 장소·이동 정보를 맞추는 중 · \(String(describing: done))/\(String(describing: total))")
                }
            })
        await applyNewScenes(session, tripID: tripID, force: true)
    }

    /// Whether each guessed landmark's photos show it, asked of this Mac's model one stay at a time while
    /// nothing else runs, and kept: a yes raises the guess, a sure no makes it read more quietly. It never
    /// accepts one; the owner's 맞아요 or 여기가 아니에요 wins. Only the visits are shown again afterwards.
    /// A reading can make another stay worth asking (a guess that gave way, one newly shown), so the
    /// check runs again until nothing new is read; then those visits are not looked at again until a
    /// route search finds them anew.
    private func checkLandmarksWhenIdle(_ session: LibrarySession, tripID: UUID, model: String) async {
        guard await waitToAskModel(tripID: tripID) else { return }
        let days = recallChronology?.days.map(\.interval) ?? []
        guard !days.isEmpty, let analysis = tripWorkspace?.analysis?.id,
              let found = try? await session.recallLandmarkVisits(tripID: tripID)?.id, found != landmarksCheckedFor else { return }
        sceneActivity = ""
        var read = 0
        for _ in 0..<5 {   // a few passes at most; readings never asked again keep each one shorter
            let ask = Self.askModelIfStillOn(model)
            let result = try? await session.checkLandmarkVisits(tripID: tripID, days: days, contextDays: recallChronology?.days ?? [],
                ask: { [weak self] question in
                    guard await self?.waitToAskModel(tripID: tripID) == true else { return .notSent }
                    return await ask(question)
                }) { done, total in
                Task { @MainActor [weak self] in
                    guard let self, done < total, self.tripWorkspace?.revision.trip.id == tripID else { return }
                    self.sceneActivity = String(localized: "로컬 모델로 사진 속 명소를 확인하는 중 · \(String(describing: done))/\(String(describing: total))")
                }
            }
            // Cancelled, or the library failed: what was read is kept, and the rest is asked another time.
            guard let result, !Task.isCancelled, tripWorkspace?.revision.trip.id == tripID else { return }
            if result.stalled { status = String(localized: "로컬 모델이 응답하지 않아 명소 사진 확인을 멈췄습니다"); break }
            read += result.read
            if result.read == 0 {
                landmarksCheckedFor = try? await session.recallLandmarkVisits(tripID: tripID)?.id
                break
            }
        }
        guard read > 0, let landmarks = try? await session.recallLandmarkVisits(tripID: tripID),
              tripWorkspace?.revision.trip.id == tripID, tripWorkspace?.analysis?.id == analysis else { return }
        recallLandmarkVisits = landmarks
    }

    /// How often, at most, scenes read meanwhile are taken in while a reading goes on.
    static let sceneApplyInterval: TimeInterval = 180
    nonisolated static let scenesTakenInKey = "recall.scenes.takenIn"

    /// When a train check last took in every scene kept for `tripID` (a whole route calculation, or
    /// `applyNewScenes`). Kept across launches, so scenes already taken in are not worked out again.
    nonisolated static func scenesTakenIn(tripID: UUID) -> Date? {
        (UserDefaults.standard.dictionary(forKey: scenesTakenInKey)?[tripID.uuidString] as? Double).map(Date.init(timeIntervalSinceReferenceDate:))
    }
    nonisolated static func markScenesTakenIn(tripID: UUID, at date: Date) {
        var marks = UserDefaults.standard.dictionary(forKey: scenesTakenInKey) ?? [:]
        marks[tripID.uuidString] = date.timeIntervalSinceReferenceDate
        UserDefaults.standard.set(marks, forKey: scenesTakenInKey)
    }

    /// The scenes the model kept for the open trip's photos since a train check last took them in are used
    /// now, without waiting for 경로 다시 찾기: the hops those photos were taken at or during are looked at again
    /// for a train (`inferRecallRailLines` touching them, the model not asked). At the end of a reading
    /// (`force`) the map is also drawn again, so its stays and the mode each hop opens with follow the new
    /// scenes; in between (at most once every `sceneApplyInterval`) only the train rides are, and the map
    /// changes only when a ride did. Nothing else is matched anew, and a camera clock's zone still waits for
    /// the next whole-trip calculation. Waits for anything the owner started and for a mode being saved;
    /// dropped when the trip or its analysis changed meanwhile. `staysChanged`: same-place evidence was
    /// added, so the map is drawn again even with no new scene.
    func applyNewScenes(_ session: LibrarySession, tripID: UUID, force: Bool, staysChanged: Bool = false) async {
        if !force, let checked = scenesApplyCheckedAt, Date().timeIntervalSince(checked) < Self.sceneApplyInterval { return }
        guard !Task.isCancelled, let workspace = tripWorkspace, workspace.revision.trip.id == tripID, !workspace.isHistorical,
              !workspace.isAnalysisStale, let analysis = workspace.analysis?.id else { return }
        scenesApplyCheckedAt = Date()
        // Never checked for trains since this app kept the time: the analysis is the best guess of the last check.
        let since = Self.scenesTakenIn(tripID: tripID) ?? workspace.analysis?.generatedAt ?? .distantPast
        let asked = Date()
        guard let fresh = try? await session.photosWithScenesRead(after: since, among: Set(workspace.photos.map(\.id))) else { return }
        guard !fresh.isEmpty || (force && staysChanged) else { Self.markScenesTakenIn(tripID: tripID, at: asked); return }
        func current() -> Bool {
            !Task.isCancelled && tripWorkspace?.revision.trip.id == tripID && tripWorkspace?.analysis?.id == analysis
        }
        // Behind the owner: a calculation, and a mode whose save or follow-up has not ended.
        guard await ownerWork.idle(of: [.libraryTask, .routeMatching, .hopModeSave, .hopFollow, .directionsSave], background: true),
              current() else { return }
        if !fresh.isEmpty {
            let places = await readPlaceStore().store
            guard current() else { return }
            let line = String(localized: "로컬 모델이 읽은 사진 \(String(describing: fresh.count))장으로 이동 다시 맞추는 중")
            sceneActivity = line
            defer { if sceneActivity == line { sceneActivity = "" } }
            do {
                _ = try await session.inferRecallRailLines(tripID: tripID, scene: nil, days: recallChronology?.days ?? [], places: places,
                    touching: fresh)
            } catch is CancellationError { return }
            catch {
                Self.routeLog.error("taking in new photo scenes failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard current() else { return }
            Self.markScenesTakenIn(tripID: tripID, at: asked)
        }
        // The rides are read again: a changed one redraws the map (the rides' own generation).
        if !force { loadRecallRailLines(); return }
        try? await refreshRecallMapIfLoaded()
        guard current() else { return }
        loadRecallRailLines()
    }

    /// Waits until nothing the owner started runs and memory allows: false when the reading should stop
    /// instead (cancelled, the trip changed, 사진 장면 읽기 turned off).
    func waitToAskModel(tripID: UUID) async -> Bool {
        while true {
            guard await ownerWork.idle(of: OwnerWork.taskOrMatching, background: true),
                  readsScenesInBackground, tripWorkspace?.revision.trip.id == tripID else { return false }
            if memoryAllowsAutomaticAI { return true }
            sceneActivity = String(localized: "메모리가 부족해 사진 장면 읽기를 잠시 멈췄습니다")
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// The light of a few photos per camera (for the clock check), the cabin scenes the trip's speeds
    /// rule out, flight photos whose scene their neighbours contradict (read again with what the
    /// app computed around each photo, and for their light), and photos of one place
    /// (`readSamePlaceWhenIdle`). Runs only while
    /// 사진 장면 읽기 is on, yields to other work, stops when the trip changes, and adds no status line
    /// of its own. Without the place store no scene is read again: there is no airport test.
    private func readWithContext(session: LibrarySession, tripID: UUID) async {
        guard !Task.isCancelled, mayReadScenesNow, let workspace = tripWorkspace, workspace.revision.trip.id == tripID,
              !workspace.isHistorical, let days = recallChronology?.days, !days.isEmpty,
              await ownerWork.idle(of: OwnerWork.taskOrMatching, background: true),
              let model = try? await LocalPhotoPlaceJudge.visionModel() else { return }
        let ask = Self.askModelIfStillOn(model)
        _ = try? await session.readClockLight(workspace: workspace, days: days, ask: ask)
        guard !Task.isCancelled, tripWorkspace?.revision.trip.id == tripID else { return }
        refreshPhotoDoubts()
        let access = await readPlaceStore()
        noteIdleStoreBlock(access.block)
        // A drive that has not answered yet: the rereads that use the place store wait for the next start rather
        // than being kept without it.
        let placesPending = access.block == .pending
        let places = access.store
        if !placesPending {
            _ = try? await session.rereadRuledOutScenes(workspace: workspace, days: days, places: places, ask: ask)
            // And the scenes of photos taken during flights that the photos around them contradict, or that were
            // never read: they decide when a clock kept the departure's zone (read at the next calculation).
            guard !Task.isCancelled, tripWorkspace?.revision.trip.id == tripID else { return }
            _ = try? await session.rereadFlightScenes(workspace: workspace, days: days, places: places, ask: ask)
        }
        guard !Task.isCancelled, tripWorkspace?.revision.trip.id == tripID else { return }
        _ = try? await session.readFlightLight(workspace: workspace, ask: ask)
        // Photos of one place: their features, then the few pairs the features left open.
        guard !Task.isCancelled, tripWorkspace?.revision.trip.id == tripID else { return }
        let samePlace = await readSamePlaceWhenIdle(session, tripID: tripID, days: days, ask: ask)
        // The scenes read again above reach their hops now, and new same-place evidence redraws the stays.
        await applyNewScenes(session, tripID: tripID, force: true, staysChanged: samePlace)
    }

    /// Works out the open trip's camera-clock doubts again from the kept light readings (none are
    /// asked for here) and sets them once. They come from the local model: with 사진 장면 읽기 off
    /// there are none.
    func refreshPhotoDoubts() {
        let days = recallChronology?.days ?? []
        guard readsScenesInBackground, let workspace = tripWorkspace, let session, !days.isEmpty else { photoClockDoubts = [:]; clockDoubtRows = []; return }
        let tripID = workspace.revision.trip.id
        Task { [weak self] in
            let flags = (try? await session.clockLightFlags(workspace: workspace, days: days)) ?? []
            guard let self, self.tripWorkspace?.revision.trip.id == tripID else { return }
            guard self.readsScenesInBackground else { self.photoClockDoubts = [:]; self.clockDoubtRows = []; return }
            var doubts: [UUID: String] = [:]
            for flag in flags { for id in flag.photoIDs where doubts[id] == nil { doubts[id] = flag.line } }
            if doubts != self.photoClockDoubts { self.photoClockDoubts = doubts }
            let rows = Self.clockDoubtRows(flags, tripID: tripID, photos: workspace.photos, days: days)
            if rows != self.clockDoubtRows { self.clockDoubtRows = rows }
        }
    }
    /// One row per flagged camera: on the first day it has a photo, at that day's first photo of it.
    static func clockDoubtRows(_ flags: [PhotoClockLight.Flag], tripID: UUID, photos: [TripPhotoMoment], days: [TripRecallDay]) -> [ClockDoubtRow] {
        flags.compactMap { flag in
            PhotoClockLight.place(of: flag, photos: photos, days: days).map {
                ClockDoubtRow(tripID: tripID, camera: flag.camera, dayID: $0.day.id, photoID: $0.photoID, words: flag.line)
            }
        }
    }

    /// [×] on the clock suggestion: "the clock is right" for that camera. Kept as a record, never edited;
    /// ⌘Z brings the suggestion back as a new record.
    func dismissClockDoubt(_ row: ClockDoubtRow, undoManager: UndoManager?) {
        answerClockDoubt(row, dismissed: true, undoManager: undoManager ?? NSApp.keyWindow?.undoManager)
    }
    private func answerClockDoubt(_ row: ClockDoubtRow, dismissed: Bool, undoManager undo: UndoManager?) {
        guard let session else { return }
        if dismissed {
            clockDoubtRows.removeAll { $0.camera == row.camera }
            photoClockDoubts = photoClockDoubts.filter { $0.value != row.words }
        }
        undo?.registerUndo(withTarget: self) { store in
            guard store.session === session else { return }
            store.answerClockDoubt(row, dismissed: !dismissed, undoManager: undo)
        }
        undo?.setActionName(String(localized: "제안 지우기"))
        enqueueEdit(failure: "시계 제안을 거두지 못했습니다", outcome: EditWriteOutcome(), unless: nil) { [weak self] in
            defer { self?.refreshPhotoDoubts() }
            if dismissed { try await session.dismissClockDoubt(camera: row.camera, tripID: row.tripID) } else { try await session.reopenClockDoubt(camera: row.camera, tripID: row.tripID) }
        }
    }

    /// A trip opened with no landmark visits kept gets them worked out once while the app is idle, from the
    /// place store when it opens in time (`recognizeMissingLandmarkVisits`): the 'you visited this?'
    /// suggestions then do not wait for a full 경로 다시 찾기. It needs no model, so it does not depend on
    /// 사진 장면 읽기; when the set is new the local model's check of it is started as for any visits.
    func startBackgroundLandmarkRecognition() {
        guard let session, let workspace = tripWorkspace, !workspace.isHistorical else { return }
        let tripID = workspace.revision.trip.id, analysis = workspace.analysis?.id
        guard landmarkRecognitionStarted.insert(tripID).inserted else { return }
        landmarkRecognition?.cancel()
        let readPlaces = readPlaceStore
        landmarkRecognition = Task { [weak self] in
            // Behind the trip's own opening and anything the owner started.
            guard await self?.ownerWork.idle(of: [.tripOpening, .libraryTask, .routeMatching], background: true) == true,
                  let self, self.tripWorkspace?.revision.trip.id == tripID else { self?.landmarkRecognitionStarted.remove(tripID); return }
            // The trip's days come from its chronology, which is worked out just after the trip opens: waited for
            // a minute at most (a visit could span two days without them), then asked again at the next open.
            var waited = 0
            while self.recallChronology?.days.isEmpty ?? true, waited < 60, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1)); waited += 1
            }
            let days = self.recallChronology?.days.map(\.interval) ?? []
            guard !days.isEmpty, !Task.isCancelled, self.tripWorkspace?.revision.trip.id == tripID else {
                self.landmarkRecognitionStarted.remove(tripID); return
            }
            let set = try? await session.recognizeMissingLandmarkVisits(tripID: tripID, days: days) {
                let access = await readPlaces()
                await self.noteIdleStoreBlock(access.block)
                // Landmarks are places: without the store file, the hosted place pack's kept chunks answer.
                return await Self.keptPlaces(access)
            }
            // Visits still not kept means the place store could not be opened (a drive that has not answered,
            // or none): the trip is asked again at its next open instead of being given up on.
            if set == nil, ((try? await session.recallLandmarkVisits(tripID: tripID)) ?? nil) == nil {
                self.landmarkRecognitionStarted.remove(tripID)
            }
            guard let set, self.tripWorkspace?.revision.trip.id == tripID, self.tripWorkspace?.analysis?.id == analysis else { return }
            self.recallLandmarkVisits = set
            if self.readsWhenIdle { self.startBackgroundSceneReading() }
        }
    }
    /// From the status line: the reading stops where it is and waits for 다시 시작.
    func pauseBackgroundSceneReading() { stopBackgroundSceneReading(); sceneReadingPaused = true }
    /// Goes on with the photos still unread; what was read before the pause is kept.
    func resumeBackgroundSceneReading() { sceneReadingPaused = false; startBackgroundSceneReading() }
    func stopBackgroundSceneReading() { idleStoreRetry?.cancel(); idleStoreRetry = nil; sceneReading?.cancel(); sceneReading = nil; staleSceneReading?.cancel(); staleSceneReading = nil; sceneActivity = ""; stopBackgroundSignReading(); refreshPhotoDoubts() }
}
