import AppKit
import Foundation
import JourneyCore

/// The owner's joins and cuts of the open trip's moves (`RecallMoveJoin`): which of them the itinerary shows
/// as one line. Each is one ⌘Z step, 이동 합치기 or 이동 나누기, that takes it back or puts it back.
extension ArchiveStore {
    /// Reads the joins and cuts in force on the open trip, over the spans its photos give now.
    func loadMoveJoins() {
        guard let session, let workspace = tripWorkspace, !workspace.isHistorical else { moveJoinSpans = []; return }
        let trip = workspace.revision.trip.id
        // Another trip's never stand over this one's moves while they are read.
        if moveJoinSpans.contains(where: { $0.join.tripID != trip }) { moveJoinSpans = [] }
        Task { [weak self] in await self?.reloadMoveJoins(session, tripID: trip) }
    }

    /// 다음 이동과 합치기: every move wholly inside `start`…`end` is one line. With `takesPhotos` (이 사진들을
    /// 이동에 넣기), the photos taken in that time beside its moves are photos taken on the way too.
    func joinMoves(start: Date, end: Date, takesPhotos: Bool = false, undoManager: UndoManager?) {
        saveMoveJoin(.join, start: start, end: end, takesPhotos: takesPhotos, name: String(localized: "이동 합치기"), undoManager: undoManager)
    }

    /// 이동 나누기 over a joined line's time, or 여기서 이동 나누기 at one photo's time (`start == end`): the moves
    /// that meet there each get their own line back.
    func splitMoves(start: Date, end: Date, undoManager: UndoManager?) {
        saveMoveJoin(.apart, start: start, end: end, name: String(localized: "이동 나누기"), undoManager: undoManager)
    }

    /// Saves the word as a new chain. Its ⌘Z is registered at once, in the owner's own step, and takes back
    /// what the save wrote once that has landed.
    private func saveMoveJoin(_ kind: RecallMoveJoin.Kind, start: Date, end: Date, takesPhotos: Bool = false, name: String, undoManager: UndoManager?) {
        guard let session, let workspace = tripWorkspace, !workspace.isHistorical else { return }
        let trip = workspace.revision.trip.id
        let landing = MoveJoinLanding()
        if let undo = undoManager ?? NSApp.keyWindow?.undoManager {
            undo.registerUndo(withTarget: self) { store in store.changeMoveJoin(landing, putBack: false, tripID: trip, name: name, undoManager: undo) }
            undo.setActionName(name)
        }
        landing.write = Task { [weak self] in
            do {
                let saved = try await session.saveRecallMoveJoin(tripID: trip, kind: kind, start: start, end: end, takesPhotos: takesPhotos)
                landing.chainID = saved.chainID
                await self?.reloadMoveJoins(session, tripID: trip)
            } catch { self?.reportOnStatusLine("이동을 합치거나 나누지 못했습니다", error) }
        }
    }

    /// ⌘Z (`putBack` false) or ⇧⌘Z of a join or cut: appended to its chain, after its save has landed. Each
    /// registers the other.
    private func changeMoveJoin(_ landing: MoveJoinLanding, putBack: Bool, tripID: UUID, name: String, undoManager: UndoManager) {
        guard let session else { return }
        undoManager.registerUndo(withTarget: self) { store in
            store.changeMoveJoin(landing, putBack: !putBack, tripID: tripID, name: name, undoManager: undoManager)
        }
        undoManager.setActionName(name)
        let before = landing.write
        landing.write = Task { [weak self] in
            await before?.value
            guard let chainID = landing.chainID else { return }
            do {
                if putBack { try await session.restoreRecallMoveJoin(chainID: chainID) } else { try await session.retractRecallMoveJoin(chainID: chainID) }
                await self?.reloadMoveJoins(session, tripID: tripID)
            } catch { self?.reportOnStatusLine("이동을 합치거나 나누지 못했습니다", error) }
        }
    }

    private func reloadMoveJoins(_ session: LibrarySession, tripID: UUID) async {
        let spans = (try? await session.activeRecallMoveJoins(tripID: tripID)) ?? []
        guard self.session === session, tripWorkspace?.revision.trip.id == tripID, spans != moveJoinSpans else { return }
        moveJoinSpans = spans
    }
}

/// A join or cut being saved: the chain its save wrote, once landed, and the last write of it, which the
/// next ⌘Z or ⇧⌘Z waits for.
@MainActor private final class MoveJoinLanding {
    var chainID: UUID?
    var write: Task<Void, Never>?
}
