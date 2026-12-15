import AppKit
import Foundation
import JourneyCore

/// 출발 위치 바꾸기 / 도착 위치 바꾸기: a move's end changed from its header in the itinerary, in place.
/// The photo at that end goes to the place chosen, under its name, as one ⌘Z step, and the route is
/// worked out again as for a pin dragged on the map (`movePhotosOnMap`). An end no photo stands at gets
/// a 위치 at the move's time there instead (`addPlaceStop`), so the route ends (or leaves) at it. A name
/// typed alone renames the end's place block as its header's 이름 바꾸기 does; no photo moves for it.
extension ArchiveStore {
    /// What changing `end` of a move works on, read now: the photos of the groups its header names
    /// (`leaving`, `arriving`, in capture order; nil where it names none of the day's), the place block
    /// this end's name is, and the move's times at its two ends.
    func hopEndTarget(_ end: RecallHopEnd, rowKey: String, leaving: [UUID]?, arriving: [UUID]?, block: RecallHopEndTarget.Block?,
                      start: Date, endTime: Date, name: String?) -> RecallHopEndTarget {
        let times = Dictionary((tripWorkspace?.photos ?? []).compactMap { photo in photo.time.map { (photo.id, $0) } }) { a, _ in a }
        let ends = RecallHopEndTarget.endPhotos(leaving: leaving, arriving: arriving, start: start, end: endTime, time: { times[$0] }) { [self] id in
            tripPhotoIDs.contains(id) && hopEndCoordinate(id) != nil
        }
        let photo = end.photo(of: ends), other = (end == .start ? RecallHopEnd.end : .start).photo(of: ends)
        return RecallHopEndTarget(rowKey: rowKey, end: end, photoID: photo, block: block, coordinate: photo.flatMap(hopEndCoordinate),
                                  otherCoordinate: other.flatMap(hopEndCoordinate), time: end == .start ? start : endTime, name: name)
    }
    /// The photo a move that left the day before leaves from, for its line on the day it arrives (전날):
    /// the one a drawing of it starts at, only when it was taken by the time the move left.
    func hopDeparturePhoto(movementID: UUID, leaving start: Date) -> UUID? {
        guard let id = hopEndPhotos(movementID: movementID).start,
              let time = tripWorkspace?.photos.first(where: { $0.id == id })?.time, time <= start else { return nil }
        return id
    }
    /// Where the map stands a photo of the open trip now.
    private func hopEndCoordinate(_ id: UUID) -> GeoCoordinate? {
        guard let moment = tripWorkspace?.photos.first(where: { $0.id == id }) else { return nil }
        return (shownCoordinate(of: moment) ?? photoEstimates[id]).flatMap { $0.isNullIsland ? nil : $0 }
    }

    /// Opens the end's place field in its header; one asked for elsewhere closes.
    func beginEditingHopEnd(_ target: RecallHopEndTarget) {
        guard tripWorkspace?.isHistorical == false else { return }
        if placeStopState.placing != nil { endPlacingStop() }
        itinerary.editingHopEnd = target
    }
    /// A place taken in the field: the end stands there under its name.
    func chooseHopEnd(_ target: RecallHopEndTarget, _ candidate: RecallPlaceStopCandidate, undoManager: UndoManager?) {
        itinerary.editingHopEnd = nil
        changeHopEnd(target, to: target.change(choosing: candidate.coordinate, name: candidate.name),
                     kind: candidate.kind, source: candidate.source, undoManager: undoManager)
    }
    /// A name typed with no place for it: the end's place block takes the name where it is. False, with
    /// the field kept open and the status line saying why, for an end that is no place of the day.
    @discardableResult
    func nameHopEnd(_ target: RecallHopEndTarget, _ text: String, undoManager: UndoManager?) -> Bool {
        let change = target.change(naming: text)
        guard change != .none else {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { status = String(localized: "‘\(String(describing: name))’에 맞는 곳을 찾지 못했습니다 · 목록이나 지도에서 고르세요") }
            return false
        }
        itinerary.editingHopEnd = nil
        changeHopEnd(target, to: change, asksTime: false, undoManager: undoManager)
        return true
    }
    /// 지도에서 고르기: the field closes, and the next click on the day map puts the end there.
    func pickHopEndOnMap(_ target: RecallHopEndTarget) {
        itinerary.editingHopEnd = nil
        beginPlacingStop(.hopEnd(target))
    }
    /// Esc in the field: nothing changes and no step is left.
    func cancelEditingHopEnd() { itinerary.editingHopEnd = nil }

    /// Makes the change, as one ⌘Z step named for the end (출발/도착 위치 바꾸기).
    func changeHopEnd(_ target: RecallHopEndTarget, to change: RecallHopEndTarget.Change, kind: TripPlaceStop.Kind = .place,
                      source: TripPlaceStop.Source = .mapPoint, asksTime: Bool = true, undoManager: UndoManager?) {
        switch change {
        case .movePhoto(let id, let coordinate, let name):
            // The 위치 naming the end's block is renamed with it when a place was named, so the header says
            // the new place: one step.
            let undo = undoManager ?? NSApp?.keyWindow?.undoManager
            let namer = target.block?.namerID.flatMap { placeStopState.stop($0)?.isActive == true ? $0 : nil }
            if namer != nil { undo?.beginUndoGrouping() }
            movePhotosOnMap([id: coordinate], name: target.end.actionName, placeName: name, asksTime: asksTime, undoManager: undo)
            if let namer {
                // It stands at the block's start, with its first photo: it moves only with the photo a move
                // arrives at, the block's first. 출발 moves the block's last photo, and only renames it.
                updatePlaceStop(namer, name: name.flatMap { $0.isEmpty ? nil : $0 }, coordinate: target.end == .end ? coordinate : nil,
                                actionName: target.end.actionName, undoManager: undo)
                undo?.setActionName(target.end.actionName)
                undo?.endUndoGrouping()
            }
        case .rename(let block, let name):
            if let namer = block.namerID, placeStopState.stop(namer)?.isActive == true {
                updatePlaceStop(namer, name: name, actionName: target.end.actionName, undoManager: undoManager)
            } else if let coordinate = block.coordinate {
                let slot = RecallPlaceStopSlot(after: block.start, afterCoordinate: coordinate, before: block.start, beforeCoordinate: coordinate)
                addPlaceStop(after: slot, name: name, coordinate: coordinate, time: block.start, timeIsEstimate: true,
                             actionName: target.end.actionName, undoManager: undoManager)
            }
        case .addStop(let time, let coordinate, let name):
            guard let id = addPlaceStop(after: RecallPlaceStopSlot(), name: name, coordinate: coordinate, time: time, timeIsEstimate: true,
                                        kind: kind, source: source, actionName: target.end.actionName, undoManager: undoManager) else { return }
            if name == RecallHopEndTarget.mapPointName { nameStopFromPlaceStore(id, at: coordinate) }
        case .none:
            return
        }
    }
}
