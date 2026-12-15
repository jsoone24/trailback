import AppKit
import JourneyCore

/// 임시 보관함: photos set aside for a while at the top of the right sidebar. A held photo stays in the
/// trip and keeps a faint placeholder in the itinerary, but stands nowhere on the maps and shapes no
/// route, so a wrong place stops bending the line. It comes out by a drop in a gap of the itinerary (it
/// takes that gap's time and block), on the map (it stands there), or on its own placeholder (그대로
/// 되돌리기: nothing else changes). Every change is one undo step and is kept in the library.
extension ArchiveStore {
    /// Photos the maps leave out: those from somewhere unreachable and those in the 임시 보관함.
    var mapAwayPhotoIDs: Set<UUID> { trayPhotoIDs.isEmpty ? impossiblePhotoIDs : impossiblePhotoIDs.union(trayPhotoIDs) }

    /// Whether the open trip's 임시 보관함 shows and can be changed now: on the trip screen, not in an earlier record.
    var canUseTray: Bool { navigation == "trips" && tripWorkspace.map { !$0.isHistorical } ?? false }

    /// 임시 보관함에 넣기: one undo step. The sidebar opens, so the tray is in view. Photos put in together
    /// go in in the itinerary's order.
    func putInTray(_ ids: [UUID], undoManager: UndoManager?) {
        guard canUseTray else { return }
        if itinerary.moving.isMoving { itinerary.moving.end() }
        itinerary.newRun.cancel()
        let times = itineraryPhotoTimes
        let ordered = ids.sorted { (times[$0] ?? .distantFuture, $0.uuidString) < (times[$1] ?? .distantFuture, $1.uuidString) }
        setTrayHeld(ordered, held: true, name: "임시 보관함에 넣기", undoManager: undoManager)
        if !trayPhotoIDs.isEmpty { showsInspector = true }
    }

    /// 그대로 되돌리기: the photos are back where they were, with their own time and place.
    func takeOutOfTray(_ ids: [UUID], undoManager: UndoManager?) {
        guard canUseTray else { return }
        setTrayHeld(ids, held: false, name: "그대로 되돌리기", undoManager: undoManager)
    }

    /// Tray writes of any trip still on their way to the library.
    var trayWritesPending: Int { trayWrites.values.reduce(0, +) }

    /// The tray as `trip` should show it: emptied when another trip's tray was showing.
    func scopeTray(to trip: UUID?) {
        guard trayTripID != trip else { return }
        trayTripID = trip; trayGeneration += 1; trayPhotoIDs = []
    }

    /// Puts photos of the open trip in the tray or takes them out, shown at once and written behind the
    /// screen, as one undo step named `name` (a drop out of the tray passes the name of the move it is
    /// part of, so the two are one step). The days they belong to are recalculated once the owner pauses,
    /// and the estimates made from neighbouring photos are made again without the held ones.
    /// `skipped`: the write this one depends on (the one it takes back, or the place or time a drop out of
    /// the tray writes); when that one failed, this changes nothing either and the tray shows the library's.
    func setTrayHeld(_ ids: [UUID], held: Bool, name: String, undoManager: UndoManager?, unless skipped: EditWriteOutcome? = nil) {
        guard let session, let workspace = tripWorkspace, !workspace.isHistorical, skipped?.failed != true else { return }
        let tripID = workspace.revision.trip.id
        scopeTray(to: tripID)
        let members = Set(workspace.revision.trip.photoIDs), current = Set(trayPhotoIDs)
        var seen = Set<UUID>()
        let changed = ids.filter { members.contains($0) && current.contains($0) != held && seen.insert($0).inserted }
        guard !changed.isEmpty else { return }
        let outcome = EditWriteOutcome()
        if let undo = undoManager ?? NSApp?.keyWindow?.undoManager {
            undo.registerUndo(withTarget: self) { store in
                guard store.session === session, store.tripWorkspace?.revision.trip.id == tripID else { return }
                store.setTrayHeld(changed, held: !held, name: name, undoManager: undo, unless: outcome)
            }
            undo.setActionName(String(localized: String.LocalizationValue(name)))
        }
        if held {
            trayPhotoIDs += changed
            if let selected = selectedPhotoID, changed.contains(selected) { inPlaceEdits.clear() }
        } else {
            let out = Set(changed)
            trayPhotoIDs.removeAll { out.contains($0) }
        }
        trayGeneration += 1
        trayWrites[tripID, default: 0] += 1
        // Queued with no `unless`: when the write it depends on failed, the tray goes back to the library's.
        enqueueEdit(failure: held ? "임시 보관함에 넣지 못했습니다" : "임시 보관함에서 꺼내지 못했습니다", outcome: outcome, unless: nil) { [weak self] in
            if skipped?.failed == true {
                outcome.failed = true
                let stored = try? await session.trayPhotoIDs(tripID: tripID)
                self?.settleTrayWrite(tripID, stored)
                return
            }
            let kept: [UUID]
            do { kept = try await session.setTrayHold(tripID: tripID, photoIDs: changed, held: held) } catch {
                // What the library holds is what the tray shows again.
                let stored = try? await session.trayPhotoIDs(tripID: tripID)
                self?.settleTrayWrite(tripID, stored)
                throw error
            }
            guard let self else { return }
            self.settleTrayWrite(tripID, kept)
            guard self.tripWorkspace?.revision.trip.id == tripID else { return }
            self.scheduleEditRecalculation(retimed: [], replaced: Set(changed), previousTimes: [])
        }
    }
    /// Settles one tray write of `tripID`: the last of the trip's shows what the library holds (`kept`, or
    /// what it still holds after a write that did not happen) and places the trip's photos again.
    private func settleTrayWrite(_ tripID: UUID, _ kept: [UUID]?) {
        trayWrites[tripID, default: 1] -= 1
        if trayWrites[tripID] == 0 { trayWrites[tripID] = nil }
        guard trayWrites[tripID] == nil, tripWorkspace?.revision.trip.id == tripID, trayTripID == tripID else { return }
        if let kept, kept != trayPhotoIDs { trayPhotoIDs = kept; trayGeneration += 1 }
        reloadPhotoPlacements()
    }

    /// The tray's photos among `ids`, for a drop out of it.
    func trayPhotos(among ids: [UUID]) -> [UUID] {
        let tray = Set(trayPhotoIDs)
        return tray.isEmpty ? [] : ids.filter(tray.contains)
    }

    /// Photos dropped on the tray: put in, and a move they were part of ends.
    func dropOnTray(_ items: [String], undoManager: UndoManager?) -> Bool {
        guard canUseTray, case .photos(let ids)? = try? JournalEditorDraft.dragItem(items) else { return false }
        let inTrip = ids.filter { tripPhotoIDs.contains($0) }
        guard !inTrip.isEmpty else { return false }
        putInTray(inTrip, undoManager: undoManager)
        return true
    }
}
