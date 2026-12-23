import Foundation
import JourneyCore

/// 쉴 때 사진 읽기 (`ArchiveStore+Scenes.startBackgroundSceneReading`): while the service has no job running, the local
/// model reads the scenes of the shown trip's unread photos eight at a time, the scenes reach the train rides they
/// touch, then the readings that use the computed context and the scenes read under an older question. It starts
/// when a trip opens and after each job, waits for jobs and for memory, stops when the trip changes, and can be
/// paused and resumed (일시정지 / 다시 시작). Runs only while 쉴 때 사진 읽기 and 사진 장면 읽기 are both on.
struct IdleReadingState {
    var task: Task<Void, Never>?
    var tripID: UUID?
    var paused = false
    var activity = ""
}

struct ScenesStatus: Encodable, Sendable {
    let idleReading: Bool, sceneReading: Bool, paused: Bool, running: Bool, activity: String
    var notice: String? = nil
}
struct ScenesIdleParams: Decodable { let on: Bool }
/// Sent while the reading goes on or stops: the activity line (empty = nothing to show), and `applied` when scenes
/// reached the trip's rides so the screen reads the map and itinerary again.
struct ScenesActivity: Encodable, Sendable {
    let tripID: UUID?, activity: String, paused: Bool
    var applied: Bool = false
    var notice: String? = nil
}

extension TrailbackService {
    static var readsWhenIdle: Bool { LocalAIFeature.sceneReading.isOn() && LocalAIFeature.idleReading.isOn() }
    /// How often, at most, scenes read meanwhile are taken in while a reading goes on (`ArchiveStore.sceneApplyInterval`).
    static let sceneApplyInterval: TimeInterval = 180
    static let scenesTakenInKey = "recall.scenes.takenIn"
    static let staleSceneBatch = 12

    func scenesStatus(notice: String? = nil) -> ScenesStatus {
        ScenesStatus(idleReading: LocalAIFeature.idleReading.isOn(), sceneReading: LocalAIFeature.sceneReading.isOn(),
                     paused: idleReading.paused, running: idleReading.task != nil, activity: idleReading.activity, notice: notice)
    }

    /// The toolbar switch: on also turns 사진 장면 읽기 on and says why the model cannot read, off stops only this reading.
    func scenesSetIdle(_ on: Bool) async -> ScenesStatus {
        UserDefaults.standard.set(on, forKey: LocalAIFeature.idleReading.defaultsKey)
        guard on else { stopIdleReading(); return scenesStatus() }
        let turnedOn = !LocalAIFeature.sceneReading.isOn()
        UserDefaults.standard.set(true, forKey: LocalAIFeature.sceneReading.defaultsKey)
        idleReading.paused = false
        startIdleReading()
        let problem = await localAISettings().problem
        let words: [String] = [
            problem == "noVisionModel" ? String(localized: "이 컴퓨터에 사진을 읽을 모델이 없어 사진을 읽지 못합니다")
                : problem != nil ? String(localized: "로컬 모델(Ollama)이 실행 중이 아니라 사진을 읽지 못합니다") : nil,
            turnedOn ? String(localized: "설정의 '사진 장면 읽기'도 함께 켰습니다") : nil,
        ].compactMap { $0 }
        return scenesStatus(notice: words.isEmpty ? nil : words.joined(separator: " · "))
    }
    func scenesPause() -> ScenesStatus { stopIdleReading(); idleReading.paused = true; announceIdle(""); return scenesStatus() }
    func scenesResume() -> ScenesStatus { idleReading.paused = false; startIdleReading(); return scenesStatus() }

    func stopIdleReading() {
        idleReading.task?.cancel(); idleReading.task = nil; idleReading.activity = ""
        announceIdle("")
    }

    func announceIdle(_ activity: String, applied: Bool = false, notice: String? = nil) {
        idleReading.activity = activity
        let value = ScenesActivity(tripID: idleReading.tripID ?? shownTripID, activity: activity, paused: idleReading.paused, applied: applied, notice: notice)
        if let data = try? RPC.encoder.encode(RPC.Notification(method: "scenes.activity", params: value)) { notify(data) }
    }

    /// Starts (again) for the shown trip when the switches are on and it is not paused; a run already going for it stays.
    func startIdleReading() {
        guard Self.readsWhenIdle, !idleReading.paused, session != nil, let tripID = shownTripID else { return }
        if idleReading.task != nil, idleReading.tripID == tripID { return }
        idleReading.task?.cancel()
        idleReading.tripID = tripID
        idleReading.task = Task { [weak self] in
            await self?.runIdleReading(tripID: tripID)
            await self?.idleReadingEnded(tripID: tripID)
        }
    }
    private func idleReadingEnded(tripID: UUID) {
        guard idleReading.tripID == tripID, let task = idleReading.task, !task.isCancelled else { return }
        idleReading.task = nil
        announceIdle("")
    }

    /// Waits until no job runs and memory allows; false when the reading should stop instead (cancelled, trip changed, switch off).
    func waitToAskModel(tripID: UUID) async -> Bool {
        while true {
            guard !Task.isCancelled, shownTripID == tripID, Self.readsWhenIdle, !idleReading.paused else { return false }
            if job == nil {
                if Self.mayReadScenesNow { return true }
                announceIdle(String(localized: "메모리가 부족해 사진 장면 읽기를 잠시 멈췄습니다"))
                try? await Task.sleep(for: .seconds(30))
            } else {
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func runIdleReading(tripID: UUID) async {
        guard await waitToAskModel(tripID: tripID), let session = try? openSession(),
              let trip = try? await loadTrip(tripID, reloading: false), !trip.workspace.isHistorical else { return }
        let ids = (try? await session.unreadScenePhotos(among: trip.workspace.photos)) ?? []
        // gemma4:12b, or the model the owner picked. Nothing else is used silently.
        var resolved: String?
        while resolved == nil {
            do { resolved = try await LocalPhotoPlaceJudge.visionModel() }
            catch LocalPhotoPlaceJudge.JudgeError.noVisionModel {
                if !ids.isEmpty { announceIdle("", notice: String(localized: "사진 장면은 읽지 않습니다 · 이 컴퓨터에 사진을 읽을 모델이 없습니다. 설정에서 다른 모델을 고를 수 있습니다.")) }
                return
            } catch {
                // Ollama is not running: look again in a minute, for as long as reading stays on and this trip stays shown.
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, shownTripID == tripID, Self.readsWhenIdle else { return }
            }
        }
        guard let model = resolved else { return }
        let ask = LocalAIAsk.whileOn(.sceneReading, model: model)
        let places = await Self.routePlaceSource().store
        var checkedAt: Date?
        var index = 0, unanswered = 0
        while index < ids.count {
            guard await waitToAskModel(tripID: tripID) else { return }
            let batch = Array(ids[index..<min(index + 8, ids.count)])
            announceIdle(String(localized: "로컬 모델로 사진을 읽고 장소·이동 정보를 파악하는 중 · \(String(describing: index))/\(String(describing: ids.count))"))
            guard let result = try? await session.readPhotoScenesKeepingOutcomes(batch, tripID: tripID, days: trip.days, places: places, ask: ask) else {
                await applyNewScenes(session, trip, places: places, force: true, checkedAt: &checkedAt); return
            }
            unanswered += result.unanswered
            var notice: String?
            if unanswered > 0 {
                notice = String(localized: "사진 장면 \(String(describing: unanswered))장은 결과 미확인 · 자동으로 다시 보내지 않습니다. 설정에서 다시 읽을 수 있습니다.")
            }
            if result.stalled {
                announceIdle("", notice: String(localized: "로컬 모델이 응답하지 않아 사진 장면 읽기를 멈췄습니다 · \(String(describing: unanswered))장은 결과 미확인. 설정에서 다시 읽을 수 있습니다."))
                await applyNewScenes(session, trip, places: places, force: true, checkedAt: &checkedAt); return
            }
            if result.read == 0, result.unanswered == 0 { await applyNewScenes(session, trip, places: places, force: true, checkedAt: &checkedAt); return }
            index += batch.count
            await applyNewScenes(session, trip, places: places, force: false, checkedAt: &checkedAt, notice: notice)
        }
        guard !Task.isCancelled else { return }
        await applyNewScenes(session, trip, places: places, force: true, checkedAt: &checkedAt)
        await readWithContext(session, trip, places: places, ask: ask, checkedAt: &checkedAt)
        await checkLandmarks(session, trip, ask: ask)
        await rereadStale(session, trip, places: places, ask: ask, checkedAt: &checkedAt)
        await readSignsWhenIdle(session, trip)
    }

    /// After the scenes, the text in the photos without a trusted place is read and matched with the place data, a dozen photos
    /// at a time (`ArchiveStore.startBackgroundSignReading`). Not a job: it gives way to jobs between batches, so edits go on, and
    /// `scenes.activity` says `applied` when suggestions were found so the screen reads them.
    private func readSignsWhenIdle(_ session: LibrarySession, _ trip: OpenTrip) async {
        let tripID = trip.workspace.revision.trip.id
        guard !Task.isCancelled, shownTripID == tripID, !trip.days.isEmpty, let store = await Self.signPlaceStore() else { return }
        let lookup = SignPlaceStoreLookup(store)
        let candidates: @Sendable (E7Box) throws -> [SignPlaceCandidate] = { box in (try? lookup.candidates(in: box)) ?? [] }
        let ocr: @Sendable (UUID, Data) async -> (engine: String, lines: [SignPlaceReading.Line])? = { _, data in
            guard LocalAIFeature.sceneReading.isOn() else { return nil }
            return await SignPlaceReading.recognize(data)
        }
        let model = try? await LocalPhotoPlaceJudge.visionModel()
        let pick = model.map { LocalAIAsk.whileOn(.sceneReading, model: $0) }
        var plan: SignPlacePlan?, previous: SignPlaceRun?, found = 0
        while await waitToAskModel(tripID: tripID) {
            if plan == nil { plan = try? await session.signPlacePlan(tripID: tripID) }
            guard let plan else { break }
            announceIdle(String(localized: "로컬 모델로 사진 속 글자를 읽어 장소를 찾는 중"))
            guard let run = try? await session.readSignPlaces(plan: plan, ocr: ocr, pick: pick, days: trip.days, places: store,
                                                              candidates: candidates, batch: 12, after: previous) else { break }
            previous = run
            found += run.suggested
            if !run.continues { break }
        }
        guard !Task.isCancelled, shownTripID == tripID else { return }
        announceIdle("", applied: found > 0)
    }

    /// The scenes kept since a train check last took them in reach the hops they touch (`ArchiveStore.applyNewScenes`);
    /// `scenes.activity` then says `applied` so the screen reads the map again.
    private func applyNewScenes(_ session: LibrarySession, _ trip: OpenTrip, places: OfflinePlaceStore?, force: Bool,
                                checkedAt: inout Date?, notice: String? = nil) async {
        let tripID = trip.workspace.revision.trip.id
        if !force, let checked = checkedAt, Date().timeIntervalSince(checked) < Self.sceneApplyInterval { return }
        guard !Task.isCancelled, shownTripID == tripID, !trip.workspace.isAnalysisStale, trip.workspace.analysis != nil else { return }
        checkedAt = Date()
        let marks = UserDefaults.standard.dictionary(forKey: Self.scenesTakenInKey) ?? [:]
        let since = (marks[tripID.uuidString] as? Double).map(Date.init(timeIntervalSinceReferenceDate:))
            ?? trip.workspace.analysis?.generatedAt ?? .distantPast
        let asked = Date()
        guard let fresh = try? await session.photosWithScenesRead(after: since, among: Set(trip.workspace.photos.map(\.id))) else { return }
        func mark() {
            var marks = UserDefaults.standard.dictionary(forKey: Self.scenesTakenInKey) ?? [:]
            marks[tripID.uuidString] = asked.timeIntervalSinceReferenceDate
            UserDefaults.standard.set(marks, forKey: Self.scenesTakenInKey)
        }
        guard !fresh.isEmpty else { mark(); return }
        guard await waitToAskModel(tripID: tripID) else { return }
        announceIdle(String(localized: "로컬 모델이 읽은 사진 \(String(describing: fresh.count))장으로 이동 다시 맞추는 중"))
        do {
            _ = try await session.inferRecallRailLines(tripID: tripID, scene: nil, days: trip.days, places: places, touching: fresh)
        } catch { return }
        guard !Task.isCancelled, shownTripID == tripID else { return }
        mark()
        opened[tripID] = nil
        announceIdle("", applied: true, notice: notice)
    }

    /// The light of a few photos per camera, the cabin scenes the speeds rule out and the flight photos their neighbours
    /// contradict, read again with what the app computed around each (`ArchiveStore.readWithContext`, without the
    /// same-place pass). Without the place store no scene is read again: there is no airport test.
    private func readWithContext(_ session: LibrarySession, _ trip: OpenTrip, places: OfflinePlaceStore?, ask: @escaping LocalAIAsker,
                                 checkedAt: inout Date?) async {
        let tripID = trip.workspace.revision.trip.id
        guard !trip.days.isEmpty, await waitToAskModel(tripID: tripID) else { return }
        _ = try? await session.readClockLight(workspace: trip.workspace, days: trip.days, ask: ask)
        guard !Task.isCancelled, shownTripID == tripID else { return }
        if places != nil {
            _ = try? await session.rereadRuledOutScenes(workspace: trip.workspace, days: trip.days, places: places, ask: ask)
            guard !Task.isCancelled, shownTripID == tripID else { return }
            _ = try? await session.rereadFlightScenes(workspace: trip.workspace, days: trip.days, places: places, ask: ask)
        }
        guard !Task.isCancelled, shownTripID == tripID else { return }
        _ = try? await session.readFlightLight(workspace: trip.workspace, ask: ask)
        // Photos of one place: their features, then the few pairs the features left open (`readSamePlaceWhenIdle`).
        guard !Task.isCancelled, shownTripID == tripID else { return }
        var samePlace = false
        while await waitToAskModel(tripID: tripID) {
            guard let done = try? await session.prepareSamePlaceFeatures(tripID: tripID, limit: 200), !Task.isCancelled else { break }
            if done.computed > 0 { samePlace = true }
            if done.pending == 0 || done.computed == 0 { break }
        }
        if await waitToAskModel(tripID: tripID) {
            let answered = (try? await session.askSamePlaceQuestions(tripID: tripID, days: trip.days, ask: { [weak self] question in
                guard let self, await self.waitToAskModel(tripID: tripID) else { return .notSent }
                return await ask(question)
            })) ?? 0
            samePlace = samePlace || answered > 0
        }
        if samePlace { opened[tripID] = nil; announceIdle("", applied: true) }
        await applyNewScenes(session, trip, places: places, force: true, checkedAt: &checkedAt)
    }

    /// Whether each guessed landmark's photos show it, asked of the local model one stay at a time while nothing else runs, and
    /// kept: a yes raises the guess, a sure no makes it read more quietly. It never accepts one (`checkLandmarksWhenIdle`).
    private func checkLandmarks(_ session: LibrarySession, _ trip: OpenTrip, ask: @escaping LocalAIAsker) async {
        let tripID = trip.workspace.revision.trip.id
        guard !trip.days.isEmpty, trip.workspace.analysis != nil, await waitToAskModel(tripID: tripID) else { return }
        var read = 0
        for _ in 0..<5 {   // a few passes at most; readings never asked again keep each one shorter
            let result = try? await session.checkLandmarkVisits(tripID: tripID, days: trip.days.map(\.interval), contextDays: trip.days,
                ask: { [weak self] question in
                    guard let self, await self.waitToAskModel(tripID: tripID) else { return .notSent }
                    return await ask(question)
                }) { done, total in
                Task { [weak self] in
                    guard done < total else { return }
                    await self?.announceIdle(String(localized: "로컬 모델로 사진 속 명소를 확인하는 중 · \(String(describing: done))/\(String(describing: total))"))
                }
            }
            guard let result, !Task.isCancelled, shownTripID == tripID else { return }
            if result.stalled { announceIdle("", notice: String(localized: "로컬 모델이 응답하지 않아 명소 사진 확인을 멈췄습니다")); break }
            read += result.read
            if result.read == 0 { break }
        }
        guard read > 0 else { announceIdle(""); return }
        opened[tripID] = nil
        announceIdle("", applied: true)
    }

    /// Scenes read under an older question, asked again with their context a batch at a time until none is left
    /// (`ArchiveStore.rereadStaleScenesWhenIdle`); only with the place store.
    private func rereadStale(_ session: LibrarySession, _ trip: OpenTrip, places: OfflinePlaceStore?, ask: @escaping LocalAIAsker,
                             checkedAt: inout Date?) async {
        let tripID = trip.workspace.revision.trip.id
        guard places != nil, !trip.days.isEmpty,
              let first = try? await session.staleScenePhotos(workspace: trip.workspace, limit: 1), !first.isEmpty,
              await waitToAskModel(tripID: tripID) else { return }
        _ = try? await session.rereadStaleScenes(workspace: trip.workspace, days: trip.days, places: places, batch: Self.staleSceneBatch, ask: ask,
            proceed: { [weak self] in
                guard let self else { return false }
                await self.announceIdle("")
                return await self.waitToAskModel(tripID: tripID)
            },
            progress: { [weak self] done, total in
                Task { await self?.announceIdle(String(localized: "로컬 모델로 사진을 다시 읽고 장소·이동 정보를 맞추는 중 · \(String(describing: done))/\(String(describing: total))")) }
            })
        await applyNewScenes(session, trip, places: places, force: true, checkedAt: &checkedAt)
    }
}
