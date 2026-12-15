import AppKit
import Foundation
import JourneyCore

/// The landmarks the open trip's photos were taken at (`LibrarySession.recognizeLandmarkVisits`), read
/// from the library only, and the owner's answers to them.
extension ArchiveStore {
    /// The visit an itinerary group or map pin stands for, when it is one.
    func landmarkVisit(for context: RecallPhotoEpisodeContext?) -> RecallLandmarkVisit? {
        guard let context, context.basis == .landmarkVisit else { return nil }
        return recallLandmarkVisits?.visit(context.id)
    }

    /// 맞아요 (명소 추가), 여기가 아니에요 (추천 지우기) or 대신 <name>: kept with the trip and shown at once.
    /// ⌘Z gives the answer in force before again, or with none, takes it back (`clearLandmarkAnswer`).
    func answerLandmarkVisit(_ visit: RecallLandmarkVisit, _ decision: LandmarkVisitAnswer.Decision, undoManager: UndoManager? = nil) {
        guard let session, let trip = tripWorkspace?.revision.trip.id else { return }
        let undo = undoManager ?? NSApp.keyWindow?.undoManager
        // The visits may have been worked out again since the owner saw this one: the answer goes to the
        // visit of the same landmark and photos. With none left there is nothing to answer and nothing to undo.
        // A ⇧⌘Z answers the visit its ⌘Z put back, which the set shown may not hold yet.
        let redoing = undo?.isUndoing == true || undo?.isRedoing == true
        guard let shown = redoing ? visit : recallLandmarkVisits?.visit(matching: visit) else {
            status = String(localized: "그사이 명소를 다시 찾으면서 이 추천이 없어져 답을 저장하지 않았습니다."); return
        }
        // Registered now, in the owner's own step, so 모두 추가 stays one ⌘Z; an answer the library then
        // finds no visit for leaves that ⌘Z doing nothing.
        let landed = LandmarkAnswerLanding()
        if let undo {
            undo.registerUndo(withTarget: self) { store in
                guard landed.kept, store.tripWorkspace?.revision.trip.id == trip else { return }
                store.clearLandmarkAnswer(restoring: shown, undoManager: undo, redo: decision)
            }
            undo.setActionName(Self.landmarkActionName(decision))
        }
        // Outside `perform`, so that an answer given while a route is worked out is kept, not refused.
        Task { [weak self] in
            do {
                guard try await session.answerLandmarkVisit(tripID: trip, seen: shown, decision: decision) != nil else {
                    landed.kept = false
                    self?.status = String(localized: "그사이 명소를 다시 찾으면서 이 추천이 없어져 답을 저장하지 않았습니다."); return
                }
                // Read back after the write: several answers at once (모두 추가) end on the newest set.
                let latest = try await session.recallLandmarkVisits(tripID: trip)
                guard let self, self.tripWorkspace?.revision.trip.id == trip, let latest else { return }
                self.recallLandmarkVisits = latest
            } catch { landed.kept = false; self?.reportOnStatusLine("명소 답을 저장하지 못했습니다", error) }
        }
    }

    /// One answer for visits of the same landmark asked about once (`RecallLandmarkRuns`): one ⌘Z.
    func answerLandmarkVisits(_ visits: [RecallLandmarkVisit], _ decision: LandmarkVisitAnswer.Decision, undoManager: UndoManager? = nil) {
        guard visits.count > 1 else { if let visit = visits.first { answerLandmarkVisit(visit, decision, undoManager: undoManager) }; return }
        let undo = undoManager ?? NSApp.keyWindow?.undoManager
        undo?.beginUndoGrouping()
        for visit in visits { answerLandmarkVisit(visit, decision, undoManager: undo) }
        undo?.setActionName(Self.landmarkActionName(decision))
        undo?.endUndoGrouping()
    }

    /// ⌘Z of a landmark answer: `visit` is as it was before the answer (added, or a guess); ⇧⌘Z gives `redo`.
    private func clearLandmarkAnswer(restoring visit: RecallLandmarkVisit, undoManager: UndoManager, redo: LandmarkVisitAnswer.Decision) {
        guard let session, let trip = tripWorkspace?.revision.trip.id else { return }
        undoManager.registerUndo(withTarget: self) { store in
            guard store.tripWorkspace?.revision.trip.id == trip else { return }
            store.answerLandmarkVisit(visit, redo, undoManager: undoManager)
        }
        undoManager.setActionName(Self.landmarkActionName(redo))
        Task { [weak self] in
            do {
                try await session.clearLandmarkAnswer(tripID: trip, restoring: visit, undoing: redo)
                let latest = try await session.recallLandmarkVisits(tripID: trip)
                guard let self, self.tripWorkspace?.revision.trip.id == trip, let latest else { return }
                self.recallLandmarkVisits = latest
            } catch { self?.reportOnStatusLine("명소 답을 되돌리지 못했습니다", error) }
        }
    }

    private static func landmarkActionName(_ decision: LandmarkVisitAnswer.Decision) -> String {
        switch decision {
        case .confirmed: String(localized: "명소 추가")
        case .rejected: String(localized: "추천 지우기")
        case .chose: String(localized: "다른 명소로 바꾸기")
        case .cleared: String(localized: "명소 답 되돌리기")
        }
    }
}

/// Whether a landmark answer was kept: its ⌘Z, registered before the library answered, does nothing otherwise.
@MainActor private final class LandmarkAnswerLanding { var kept = true }
