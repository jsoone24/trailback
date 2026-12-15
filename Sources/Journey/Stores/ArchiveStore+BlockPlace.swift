import AppKit
import JourneyCore

/// Which block photos are put into by a block edit, for where they stand (`BlockPlace`).
enum BlockPlaceChange: Equatable {
    /// 묶음 합치기 of two runs side by side, the earlier first.
    case merge([UUID], [UUID])
}

extension ArchiveStore {
    /// One undoable edit of a day's photo blocks in the open record `draft`, then, in the same undo step,
    /// what it does to where the photos it put into a block stand (`change`). A refused edit says why on
    /// the day's error line and changes nothing.
    @discardableResult
    func blockEdit(_ name: String, in draft: JournalEditorDraft, dayID: String, undoManager: UndoManager?, places change: BlockPlaceChange? = nil,
                   _ operation: (inout JournalNotebook) throws -> Void) -> Bool {
        // A new edit: a question still asked about an earlier one is let go.
        _ = inPlaceEdits.begin(photo: nil)
        let done = draft.edit(name, store: self, undoManager: undoManager, operation)
        guard done, case .merge(let earlier, let later)? = change else { return done }
        let (incoming, block) = BlockPlace.mergeSides(earlier, later, placement: Self.mapPlacement(of: earlier + later, in: draft.notebook))
        placeInBlock(incoming, into: block, placement: Self.mapPlacement(of: block, in: draft.notebook),
            verb: "합친", name: name, undoManager: undoManager)
        return true
    }

    /// Gives the owner's blocks made before block edits set a photo's place the place they stand at: a photo
    /// of a block that stands far from where the rest of the block agrees (`BlockPlace.loosePhotos`) takes
    /// the block's place as the owner's placement, the way one merged into it now does, so a stray fix in a
    /// block merged long ago no longer drags the route. Asked under the block (원래 위치로 / 그대로); a photo
    /// put back, kept or placed by the owner is never placed by this again. Written by `setPhotoPlaces`
    /// (originals and GPS untouched); an undo step of its own is not registered, the question is the way back.
    /// Runs when the open trip's photo places have been read in, and again with each recalculation.
    func settleOwnerBlockPlaces() {
        guard let workspace = tripWorkspace, !workspace.isHistorical, !workspace.observations.isEmpty, recallOpening == nil,
              selectedTripID == workspace.revision.trip.id, placementsReadTripID == workspace.revision.trip.id, let journals = journalState, let temporal = snapshot?.temporal else { return }
        let tripID = workspace.revision.trip.id
        // The owner's blocks of the trip, worked out once: one reading of the photos and readings for all
        // of them, not one per block.
        var cells: [JournalCell] = []
        for day in journals.days where day.tripID == tripID {
            cells += (journals.revision(for: day.id)?.cells ?? []).filter { JournalPhotoRuns.isRun($0) && $0.mapPlacement != .spread }
        }
        guard !cells.isEmpty else { return }
        let done = temporal.blockPlacedPhotoIDs.union(settledBlockPhotoIDs)
        let known = Dictionary(blockPlacePhotos(Array(Set(cells.flatMap(\.photoIDs)))).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for cell in cells {
            let block = cell.photoIDs.compactMap { known[$0] }
            let loose = BlockPlace.loosePhotos(in: block, placement: cell.mapPlacement).filter { !done.contains($0) }
            guard !loose.isEmpty else { continue }
            settledBlockPhotoIDs.formUnion(loose)
            let rest = block.map(\.id).filter { !loose.contains($0) }
            placeInBlock(loose, into: rest, placement: cell.mapPlacement, verb: "묶음에서 멀리 찍힌", name: "묶음 사진 위치 맞추기",
                undoManager: UndoManager(), askedWhenDayShown: true)
        }
    }

    /// Puts photos put into a block (`incoming`, into the block that held `block`) at the block's place,
    /// or offers it (`BlockPlace.plan`), and asks about it under that block (이어서 묻기): 원래 위치로 after
    /// a move, 묶음 위치로 for a photo the owner placed or named, 맞추기 along a spread block. The places
    /// are written by `setPhotoPlaces` with `name`, inside the edit's own undo step: one ⌘Z takes back the
    /// edit, the places and the question. `times`: the times the incoming photos take with the edit (a
    /// landing's), where they differ from the ones they have. `askedWhenDayShown`: the app's own pass, not an
    /// edit the owner made on the day shown, so the question waits for the day of its block to be shown
    /// (`EditFollowUp.boundTo`). Returns the photos the question is about.
    @discardableResult
    func placeInBlock(_ incoming: [UUID], times: [UUID: Date] = [:], into block: [UUID], placement: JournalCell.MapPlacement?, verb: String,
                      name: String, undoManager: UndoManager?, askedWhenDayShown: Bool = false) -> Set<UUID> {
        let arriving = blockPlacePhotos(incoming).map { photo in
            times[photo.id].map { BlockPlace.Photo(id: photo.id, time: $0, coordinate: photo.coordinate, kind: photo.kind, reading: photo.reading) } ?? photo
        }
        let kinds = Dictionary(arriving.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        // Under the block, by the first of the photos in capture order.
        let order = itineraryPhotoTimes
        func first(_ ids: [UUID]) -> UUID {
            ids.min { (order[$0] ?? .distantFuture, $0.uuidString) < (order[$1] ?? .distantFuture, $1.uuidString) } ?? incoming[0]
        }
        func site(_ ids: [UUID]) -> EditFollowUp.Site { .block(first(ids)) }
        func bound(_ ids: [UUID]) -> Date? { askedWhenDayShown ? order[first(ids)] : nil }
        switch BlockPlace.plan(incoming: arriving, into: blockPlacePhotos(block), placement: placement) {
        case .nothing: return []
        case .toPlace(let place, let move, let offered):
            if !move.isEmpty {
                let written = blockPlaces(move.map { ($0, place) })
                let before = Dictionary(uniqueKeysWithValues: written.keys.map { ($0, pendingPlaceSetting(for: $0) ?? .recorded) })
                setPhotoPlaces(written, name: name, undoManager: undoManager)
                // `verb` is a Korean literal from the edit; each known one is a whole sentence to localize.
                let moved: String
                switch verb {
                case "합친": moved = String(localized: "합친 사진 \(String(describing: move.count))장을 묶음 위치로 옮겼습니다")
                case "넣은": moved = String(localized: "넣은 사진 \(String(describing: move.count))장을 묶음 위치로 옮겼습니다")
                case "묶음에서 멀리 찍힌": moved = String(localized: "묶음에서 멀리 찍힌 사진 \(String(describing: move.count))장을 묶음 위치로 옮겼습니다")
                default: moved = String(localized: "\(String(describing: verb)) 사진 \(String(describing: move.count))장을 묶음 위치로 옮겼습니다")
                }
                inPlaceEdits.offer(EditFollowUp(site: site(move + offered), question: moved,
                    acceptTitle: String(localized: "원래 위치로"), declineTitle: String(localized: "그대로"), recommendsAccept: false, boundTo: bound(move + offered)) { [weak self] undo in
                    guard let self else { return }
                    // Only a photo still at the place the edit gave it goes back: one placed again since
                    // keeps its newer place.
                    let back = before.filter { self.pendingPlaceSetting(for: $0.key)?.anchor == written[$0.key]?.anchor }
                    self.setPhotoPlaces(back, name: "원래 위치로", undoManager: undo)
                })
            }
            if !offered.isEmpty {
                let targets = blockPlaces(offered.map { ($0, place) })
                offerBlockFollowUp(EditFollowUp(site: site(move + offered),
                    question: String(localized: "직접 정한 위치나 이름이 있는 사진 \(String(describing: offered.count))장은 그대로 두었습니다. 묶음 위치로 옮길까요?"),
                    acceptTitle: String(localized: "묶음 위치로"), declineTitle: String(localized: "그대로"), recommendsAccept: false, boundTo: bound(move + offered)) { [weak self] undo in
                    self?.setPhotoPlaces(targets, name: "묶음 위치 맞추기", undoManager: undo)
                }, undoManager: move.isEmpty ? undoManager : nil)
            }
            return Set(move + offered)
        case .offer(let offers):
            let ids = offers.keys.sorted { $0.uuidString < $1.uuidString }
            let targets = blockPlaces(ids.compactMap { id in offers[id].map { (id, $0) } })
            // 맞추기 comes first only when what it replaces is the app's estimate: a recorded position is evidence.
            offerBlockFollowUp(EditFollowUp(site: site(ids),
                question: offers.count == 1 ? String(localized: "이 사진 위치도 묶음에 맞출까요?") : String(localized: "이 사진 \(String(describing: offers.count))장 위치도 묶음에 맞출까요?"),
                acceptTitle: String(localized: "맞추기"), declineTitle: String(localized: "그대로"), recommendsAccept: ids.allSatisfy { kinds[$0] == .estimate }, boundTo: bound(ids)) { [weak self] undo in
                self?.setPhotoPlaces(targets, name: "묶음 위치 맞추기", undoManager: undo)
            }, undoManager: undoManager)
            return Set(ids)
        }
    }

    /// The owner placements that stand photos at the block's place. A name the owner gave a photo stays
    /// with it at its new place; the map place it named, at another position, does not.
    private func blockPlaces(_ targets: [(UUID, GeoCoordinate)]) -> [UUID: PhotoPlaceSetting] {
        var places: [UUID: PhotoPlaceSetting] = [:]
        for (id, coordinate) in targets {
            let name = pendingPlaceSetting(for: id)?.anchor?.placeName ?? ""
            guard let anchor = try? ManualPhotoAnchor(placeName: name, coordinate: coordinate, radiusMeters: nil,
                reason: LibrarySession.BlockPlacement.reason, originalSHA256: photo(id)?.contentDigest) else { continue }
            places[id] = PhotoPlaceSetting(anchor: anchor)
        }
        return places
    }

    /// A question that writes nothing until it is answered goes with the edit it is about: undoing that
    /// edit takes it off the screen. (One after a move goes with the move's own undo.)
    private func offerBlockFollowUp(_ followUp: EditFollowUp, undoManager: UndoManager?) {
        inPlaceEdits.offer(followUp)
        undoManager?.registerUndo(withTarget: self) { $0.inPlaceEdits.withdraw(followUp.id) }
    }

    /// The map placement of the owner's block holding `photos` in `notebook`.
    static func mapPlacement(of photos: [UUID], in notebook: JournalNotebook?) -> JournalCell.MapPlacement? {
        guard let photo = photos.first else { return nil }
        return notebook?.cells.first { JournalPhotoRuns.isRun($0) && $0.photoIDs.contains(photo) }?.mapPlacement
    }

    /// Where the map and the route stand each photo now, with the reading the map's stay of a block is
    /// worked out from. A place, a name or a trusted position the owner gave makes the photo the owner's
    /// to move. A photo set aside as unreachable stands nowhere.
    func blockPlacePhotos(_ ids: [UUID]) -> [BlockPlace.Photo] {
        guard let workspace = tripWorkspace else { return [] }
        let wanted = Set(ids)
        var moments: [UUID: TripPhotoMoment] = [:], readings: [UUID: TrackObservation] = [:]
        for moment in workspace.photos where wanted.contains(moment.id) { moments[moment.id] = moment }
        // As the map reads them (`recallPhotoStays`): a photo's first reading of the trip's.
        for observation in workspace.observations where observation.origin != .timelineDerived && !observation.coordinate.isNullIsland {
            if let photo = observation.recallPhotoID, wanted.contains(photo), readings[photo] == nil { readings[photo] = observation }
        }
        let temporal = snapshot?.temporal
        return ids.compactMap { id in
            guard let moment = moments[id] else { return nil }
            let reading = readings[id]
            let choice = photoPlacementChoices[id]
            let owner = moment.locationBasis == .humanAnchor || moment.locationBasis == .reviewedEstimate
                || choice == .recorded || choice == .confirmed
                || reading?.origin == .humanPhotoPlace || reading?.origin == .reviewedPhotoLocation
            let named = temporal?.locationRevision(for: id)?.placeAssociationOnly == true
            // Before the trip's route is first worked out there are no readings: a photo's own GPS stands in.
            let embedded = workspace.observations.isEmpty && moment.locationBasis == .embedded ? moment.coordinate : nil
            let sample = reading.map {
                RecallPhotoStays.Sample(id: $0.id, time: $0.timestamp, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters, reader: $0.segmentID)
            } ?? embedded.map { RecallPhotoStays.Sample(id: id, time: moment.time ?? .distantPast, coordinate: $0, accuracyMeters: nil, reader: "") }
            let kind: BlockPlace.Photo.Kind = owner ? .owner : named ? .named : reading?.origin == .photoGPS || embedded != nil ? .gps : .estimate
            let shown = reading?.coordinate ?? (impossiblePhotoIDs.contains(id) ? nil : photoEstimates[id] ?? moment.coordinate)
            return .init(id: id, time: moment.time, coordinate: shown, kind: kind, reading: sample)
        }
    }
}
