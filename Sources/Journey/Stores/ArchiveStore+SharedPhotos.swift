import AppKit
import Foundation
import JourneyCore

/// Photos someone else sent after the trip: the messenger dropped their capture time and position.
/// Behind the screen, after the moves' scenes are read, the app looks for the traveller's own photos
/// of the same scene and places each received photo at the time and place it borrows from them
/// (an estimate, shown like any inferred photo; the original file is never changed). The single
/// status line shows how far it has got.
extension ArchiveStore {
    /// Runs for the whole trip only. When an estimate changed a photo's time, or brought a received
    /// photo into the trip, the trip is analysed again with every road kept (no route point moved),
    /// so the itinerary and the map show the photo at its estimated moment.
    func estimateReceivedPhotos(tripID: UUID, wholeTrip: Bool, readsScenes: Bool, steps: RouteCalculationSteps) async throws {
        guard wholeTrip, let session else { return }
        showRouteStep(steps, .receivedPhotos)
        // The local model chooses among the trip's own places only when reading scenes is on and it runs on this Mac.
        let model = readsScenes ? try? await LocalPhotoPlaceJudge.visionModel() : nil
        let outcome: SharedPhotoRecoveryOutcome
        do {
            outcome = try await session.recoverSharedPhotos(tripID: tripID, questioner: model.map(Self.receivedPhotoQuestioner)) { done, total in
                Task { @MainActor [weak self] in
                    guard let self, total > 0, self.selectedTripID == tripID else { return }
                    self.showRouteStep(steps, .receivedPhotos, done: done, total: total, reported: true)
                }
            }
        } catch is CancellationError { throw CancellationError() }
        // The trip changed meanwhile, or a thumbnail could not be read: the next run tries again; the route work goes on.
        catch { return }
        guard self.session === session, selectedTripID == tripID else { return }
        // Features still to compute: nothing is placed until every photo it could match has one; the next refine carries on.
        if outcome.pendingFeatures > 0 { return }
        if outcome.timesChanged > 0 || outcome.joined > 0 {
            showRouteStep(steps, .receivedPhotos, doing: String(localized: "받은 사진을 추정한 시각에 놓는 중"))
            _ = try await session.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
            guard self.session === session, selectedTripID == tripID else { return }
            selectedTripAnalysisID = nil
            try await self.reloadSnapshot(session)
            try await refreshTripWorkspaceIfLoaded()
        } else if outcome.estimated > 0 {
            reloadPhotoPlacements()
        }
    }

    /// Photos of one place, while the app is otherwise idle and 사진 장면 읽기 is on: the trip's located
    /// photos get their visual feature on this Mac (Apple Vision on the thumbnails; nothing is sent), a
    /// few hundred at a time, so a stay is not split where a phone's position jumped indoors while the
    /// photos show the same room. Then the local model is asked about the few photos one clear feature
    /// match short of a stay's place; its answers only ever add evidence. None of it is in the calculation
    /// the owner waits for; true when anything was added, so the caller draws the stays again.
    @discardableResult
    func readSamePlaceWhenIdle(_ session: LibrarySession, tripID: UUID, days: [TripRecallDay], ask: @escaping LocalAIAsker) async -> Bool {
        var added = false
        while await waitToAskModel(tripID: tripID) {
            guard let done = try? await session.prepareSamePlaceFeatures(tripID: tripID, limit: 200), !Task.isCancelled else { return added }
            if done.computed > 0 { added = true }
            if done.pending == 0 || done.computed == 0 { break }
        }
        guard !Task.isCancelled, await waitToAskModel(tripID: tripID) else { return added }
        let answered = (try? await session.askSamePlaceQuestions(tripID: tripID, days: days, ask: { question in
            guard await self.waitToAskModel(tripID: tripID) else { return .notSent }
            return await ask(question)
        })) ?? 0
        return added || answered > 0
    }

    /// Asks the local model only while 사진 장면 읽기 is still on: turned off mid-run, the rest is not sent
    /// (no answer is kept, so it is asked another time).
    nonisolated static func receivedPhotoQuestioner(model: String) -> SharedPhotoQuestioner {
        let local = SharedPhotoQuestioner.local(model: model)
        return SharedPhotoQuestioner(model: model) { photo, candidates in
            LocalAIFeature.sceneReading.isOn() ? await local.ask(photo, candidates) : nil
        }
    }

    /// The estimate record of a received photo in the open trip, when the app placed it.
    func receivedPhotoEstimate(_ photoID: UUID) async -> SharedPhotoEstimateRevision? {
        guard let session, let tripID = selectedTripID else { return nil }
        return try? await session.sharedPhotoEstimates(tripID: tripID)[photoID]
    }

    enum ReceivedPhotoDecision { case confirm, reject, reopen }

    /// The owner keeps (time and pinned place), rejects, or takes back a decision about a received
    /// photo's estimate. ⌘Z takes it back; the day it touches is recalculated.
    /// `reopening` is the decision a `.reopen` takes back, so that redo makes it again.
    func decideReceivedPhoto(_ photoID: UUID, _ decision: ReceivedPhotoDecision, reopening: ReceivedPhotoDecision? = nil,
        undoManager: UndoManager? = nil) {
        guard let session, let tripID = selectedTripID else { return }
        let before = tripWorkspace?.photos.first { $0.id == photoID }?.time
        // Registered now, so that while an undo runs this registration becomes its redo.
        let opposite: ReceivedPhotoDecision? = decision == .reopen ? reopening : .reopen
        if let opposite, let undo = undoManager ?? NSApp.keyWindow?.undoManager {
            undo.registerUndo(withTarget: self) { store in
                guard store.selectedTripID == tripID else { return }
                store.decideReceivedPhoto(photoID, opposite, reopening: decision, undoManager: undo)
            }
            undo.setActionName(String(localized: "받은 사진 추정"))
        }
        Task { [weak self] in
            do {
                switch decision {
                case .confirm: try await session.confirmSharedPhotoEstimate(tripID: tripID, photoID: photoID)
                case .reject: try await session.rejectSharedPhotoEstimate(tripID: tripID, photoID: photoID)
                case .reopen: try await session.reopenSharedPhotoEstimate(tripID: tripID, photoID: photoID)
                }
                guard let self, self.selectedTripID == tripID else { return }
                self.status = switch decision {
                case .confirm: String(localized: "받은 사진의 추정 시각과 위치를 확인했습니다. 원본 사진은 그대로입니다.")
                case .reject: String(localized: "받은 사진의 추정을 거두었습니다. 원본 사진은 그대로입니다.")
                case .reopen: String(localized: "받은 사진의 추정을 다시 앱이 정한 값으로 되돌렸습니다.")
                }
                try await self.reloadSnapshot(session)
                try await self.refreshTripWorkspaceIfLoaded()
                self.reloadPhotoPlacements()
                // The day it was on before and the day it is on now.
                let after = self.tripWorkspace?.photos.first { $0.id == photoID }?.time
                guard let workspace = self.tripWorkspace, let days = try? self.recallDays(for: workspace) else { return }
                let touched = days.filter { day in [before, after].compactMap { $0 }.contains { day.contains($0) } }
                // Queued like an edit's pass: while route work runs it waits for it instead of being refused.
                if touched.count == 1 { self.recalculateSoon(photos: [photoID], previousTimes: before.map { [$0] } ?? [], tripID: tripID) }
                else if !touched.isEmpty { self.recalculateSoon(photos: [], days: touched, tripID: tripID) }
            } catch { self?.reportOnStatusLine("받은 사진 추정을 저장하지 못했습니다", error) }
        }
    }
}
