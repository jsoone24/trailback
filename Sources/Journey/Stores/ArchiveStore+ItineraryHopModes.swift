import AppKit
import JourneyCore

/// What the itinerary shows and changes in place: photo counts in the day strip, photos the route
/// leaves out for want of a usable position, and the mode saved for a hop with its history.
extension ArchiveStore {
    /// How many photos each day of the open trip shows, by day id, with the photos the owner put in
    /// another day counted there: one pass over the trip's photos.
    func recallDayPhotoCounts(_ workspace: TripWorkspace, days: [TripRecallDay]) -> [String: Int] {
        let hidden = hiddenOffRoutePhotoIDs
        return PhotoDayPlacements.photoCounts(workspace.photos.lazy.filter { !hidden.contains($0.id) }, days: days,
            placements: itineraryDayPlacements)
    }

    /// Photos the route leaves out because the device marked their position as a rough guess (an error
    /// over 1 km) and nothing else places them: no estimate, and the owner has not decided yet.
    func unplacedRoutePhotos<S: Sequence>(among photos: S) -> [TripPhotoMoment] where S.Element == TripPhotoMoment {
        photos.filter { moment in
            let id = moment.id
            guard moment.locationBasis == .embedded, moment.time != nil, let coordinate = moment.coordinate, !coordinate.isNullIsland,
                  photoEstimates[id] == nil, photoPlacementChoices[id] == nil, !mapAwayPhotoIDs.contains(id),
                  let error = photo(id)?.metadata.horizontalPositioningErrorMeters else { return false }
            return error > PhotoFixFusion.coarseAccuracyMeters
        }
    }

    /// The trip's photos without a time (none recorded, or a placeholder a tool stamped when they were
    /// saved, set aside): they belong to no day and are shown once, after the trip's last day.
    func untimedTripPhotos(after day: TripRecallDay, in workspace: TripWorkspace) -> [TripPhotoMoment] {
        guard (try? recallDays(for: workspace))?.last?.id == day.id else { return [] }
        let hidden = hiddenOffRoutePhotoIDs
        return workspace.photos.filter { $0.time == nil && !hidden.contains($0.id) }
    }

    /// The modes saved for one hop of the open trip's analysis, oldest first.
    func hopModeHistory(movementID: UUID) -> HopModeHistory? {
        guard let analysisID = tripWorkspace?.analysis?.id else { return nil }
        return HopModeHistory(reviews: itineraryReviews(analysisID: analysisID)[movementID] ?? [], candidateID: movementID, analysisID: analysisID)
    }
    /// The reviews of one analysis by move, oldest first: every hop line looks its move up here instead of
    /// going through all the trip's reviews. Made again when a review is saved.
    func itineraryReviews(analysisID: UUID) -> [UUID: [TripReviewRevision]] {
        let reviews = snapshot?.trips.reviews ?? []
        let key = "\(analysisID):\(reviews.count):\(reviews.last?.id.uuidString ?? "")"
        if let cached = itinerary.reviewsByMove, cached.key == key { return cached.table }
        let table = Dictionary(grouping: reviews.lazy.filter { $0.analysisID == analysisID }, by: \.candidateID)
        itinerary.reviewsByMove = (key, table)
        return table
    }

    /// Saves the mode of a hop the directions do not draw yet (a long gap, an uncertain position, a taxi
    /// leg), or takes a hop back to an earlier choice. `nil` returns it to the automatic choice. Each
    /// save is a new revision, so the earlier ones stay in the hop's history.
    /// `name`: with the mode `.unknown`, a 기타 choice with the owner's name (`RecallOtherMode`); a
    /// `.unknown` without a name saves nothing.
    /// `actionName`: what ⌘Z says for it; by default after the choice (a mode, 기타 or 모름으로 두기).
    func saveHopMode(movementID: UUID, mode: TravelMode?, name: String? = nil, previewID: String? = nil, undoManager: UndoManager? = nil,
                     actionName: String? = nil) {
        let history = hopModeHistory(movementID: movementID)
        saveHopMode(movementID: movementID, mode: mode, name: name, replacing: (history?.current, history?.currentName),
            previewID: previewID, undoManager: undoManager, actionName: actionName ?? Self.hopModeActionName(mode))
    }
    /// What ⌘Z says for a choice saved on a hop.
    nonisolated static func hopModeActionName(_ mode: TravelMode?) -> String {
        switch mode {
        case nil: String(localized: "모름으로 두기")
        case .unknown?: String(localized: "기타 이동 수단")
        default: String(localized: "이동 수단 변경")
        }
    }
    /// `before`: the choice in force until now (with its 기타 name), which ⌘Z saves again. `actionName` nil:
    /// the save is a part of a step whose ⌘Z is registered elsewhere (`revertHop`), and registers none.
    private func saveHopMode(movementID: UUID, mode: TravelMode?, name: String?, replacing before: (mode: TravelMode?, name: String?),
                             previewID: String?, undoManager: UndoManager?, actionName: String?) {
        guard let session, let tripID = selectedTripID, let analysisID = tripWorkspace?.analysis?.id else { return }
        let other = mode == .unknown ? name.flatMap(RecallOtherMode.normalized) : nil
        guard mode != .unknown || other != nil else { return }
        if let actionName {
            registerHopModeUndo(movementID: movementID, before: before.mode, beforeName: before.name, after: mode, afterName: other,
                previewID: previewID, undoManager: undoManager, actionName: actionName)
        }
        // The row says the new mode at once; the save may wait behind road work on the library. A save of
        // this hop from its planned row waiting meanwhile no longer speaks for it.
        let token = hopModeSaves.begin(movementID: movementID, mode: mode, name: other)
        appleRecallDirections.releaseHolds(movementID: movementID)
        Task { [weak self] in
            defer { self?.hopModeSaves.end(movementID: movementID, token: token) }
            do {
                // A photo taken out or put back meanwhile may have worked the trip out again: the choice is kept
                // on the move it was made on and written on the same move of the newer analysis too.
                let title = other ?? mode.map { RecallStageText.mode($0) } ?? "자동 선택"
                let reason = other != nil ? RecallOtherMode.reason : mode != nil ? "일정의 구간에서 직접 고른 이동 수단" : "동선 수정 이력에서 자동 선택으로 되돌림"
                var now = try await session.reviewTripMove(tripID: tripID, analysisID: analysisID, movementID: movementID,
                    decision: mode == nil ? .unreviewed : .accepted, title: title, mode: mode ?? .unknown, reason: reason)
                if now == nil {
                    // The trip is being worked out again: its new analysis takes the choice along when it stands.
                    _ = await self?.ownerWork.idle(of: [.libraryTask, .tripOpening])
                    now = try await session.carryTripMoveReview(tripID: tripID, analysisID: analysisID, movementID: movementID)
                }
                guard let self, self.session === session, self.selectedTripID == tripID else { return }
                try await self.reloadSnapshot(session)
                try await self.refreshTripWorkspaceIfLoaded()
                if let previewID { self.appleRecallDirections.discardPreview(previewID) }
                // Named after the step the owner took: a part of 자동 경로로 되돌리기 (no ⌘Z of its own), else 모름으로 두기.
                self.status = mode.map { String(localized: "이 이동을 \(String(describing: RecallStageText.mode($0, other: other)))(으)로 저장했습니다") }
                    ?? (actionName == nil ? String(localized: "이 이동을 자동 경로로 되돌렸습니다") : String(localized: "이 이동을 모름으로 두었습니다"))
                guard let now else { return }
                self.followSavedHopMode(movementID: now, mode: mode, tripID: tripID)
            } catch { self?.status = String(localized: "이동 수단을 저장하지 못했습니다 · \(String(describing: error.localizedDescription))") }
        }
    }

    /// ⌘Z for a mode saved on a hop kept as its move's review: undo saves the choice in force before
    /// (or the automatic one) again, as a new revision, so the hop's history keeps both, and redraws the
    /// hop as a save does. Redo is registered by that save in turn. Nothing when nothing changes. The undo
    /// belongs to the trip and analysis open now: with another trip open, or the trip analysed again, it
    /// does nothing, since the move is no longer there to save.
    /// A 기타 choice is undone with its name (`beforeName`, `afterName`).
    func registerHopModeUndo(movementID: UUID, before: TravelMode?, beforeName: String? = nil, after: TravelMode?, afterName: String? = nil,
                             previewID: String?, undoManager: UndoManager?, actionName: String = String(localized: "이동 수단 변경")) {
        guard before != after || beforeName != afterName, let tripID = selectedTripID, let analysisID = tripWorkspace?.analysis?.id,
              let undo = undoManager ?? NSApp?.mainWindow?.undoManager else { return }
        undo.registerUndo(withTarget: self) { store in
            store.saveHopModeAgain(tripID: tripID, analysisID: analysisID, movementID: movementID, mode: before, name: beforeName,
                replacing: (after, afterName), previewID: previewID, undoManager: undo, actionName: actionName)
        }
        undo.setActionName(actionName)
    }
    /// A hop's choice saved again by ⌘Z or ⇧⌘Z on the move it was made on, of analysis `analysisID`: at once
    /// while that analysis stands, else on the same move of the newer one, once the work making it has ended.
    /// Nothing with another trip open. `actionName` nil registers no ⌘Z of its own.
    func saveHopModeAgain(tripID: UUID, analysisID: UUID, movementID: UUID, mode: TravelMode?, name: String?,
                          replacing before: (mode: TravelMode?, name: String?), previewID: String?, undoManager: UndoManager?, actionName: String?) {
        guard selectedTripID == tripID, let session else { return }
        if tripWorkspace?.analysis?.id == analysisID, tripWorkspace?.isAnalysisStale == false {
            saveHopMode(movementID: movementID, mode: mode, name: name, replacing: before, previewID: previewID,
                undoManager: undoManager, actionName: actionName)
            return
        }
        // The trip was worked out again since (a photo taken out or put back): the same move there.
        Task { @MainActor [weak self] in
            _ = await self?.ownerWork.idle(of: [.libraryTask, .tripOpening])
            guard let self, self.session === session, self.selectedTripID == tripID,
                  let now = try? await session.carryTripMoveReview(tripID: tripID, analysisID: analysisID, movementID: movementID)
            else { return }
            self.saveHopMode(movementID: now, mode: mode, name: name, replacing: before, previewID: nil,
                undoManager: undoManager, actionName: actionName)
        }
    }

    /// The move `movementID` of `analysisID` in the trip's newest analysis, once the work that changes it has
    /// ended: a library task (photos taken out or put back, the route worked out again), a trip being read in
    /// and the pass to come for the analysis (`routePassComing`). A choice the owner made on the
    /// move meanwhile is taken at once and lands there. Nil when another library or trip opened meanwhile,
    /// or the move did not survive the change.
    func movementAfterRouteWork(tripID: UUID, analysisID: UUID, movementID: UUID) async -> UUID? {
        guard let session else { return nil }
        let kinds = Self.routeChangeWaitsFor
        func waits() -> Bool { ownerWork.isActive(kinds) || routePassComing(for: tripID) }
        while true {
            while waits() {
                // The queued pass starts a moment after the last change; it then holds the library task.
                if ownerWork.isActive(kinds) { _ = await ownerWork.idle(of: kinds) } else { try? await Task.sleep(for: .milliseconds(200)) }
            }
            guard self.session === session, selectedTripID == tripID else { return nil }
            let now = try? await session.currentTripMovement(tripID: tripID, analysisID: analysisID, movementID: movementID)
            // Work begun during the look-up changes the trip again: the move is looked for once it has ended.
            if waits() { continue }
            guard self.session === session, selectedTripID == tripID else { return nil }
            return now ?? nil
        }
    }

    /// A new analysis of the open trip (photos taken out or put back, the route worked out again) gives every
    /// move a new id: the hop kept selected and the move whose 기타 name is being typed follow the same move
    /// there (`RecallMovementMatch`), at once, so 여행 > 선택한 이동 and its shortcuts keep acting on it and the
    /// name typed so far stays. A move that did not survive the change keeps its old id and acts on nothing.
    func followItinerarySelection(from earlier: TripWorkspace?) {
        guard itinerary.selectedHop != nil || itinerary.namingOther != nil, let earlier, let current = tripWorkspace,
              !earlier.isHistorical, !current.isHistorical, earlier.revision.trip.id == current.revision.trip.id else { return }
        if let naming = itinerary.namingOther, let now = RecallMovementMatch.movement(naming, of: earlier, in: current), now != naming {
            // The text first: the field's move changing lets go of a draft that is not its own.
            if itinerary.otherDraft?.movementID == naming { itinerary.otherDraft?.movementID = now }
            itinerary.namingOther = now
        }
        guard let hop = itinerary.selectedHop, let now = RecallMovementMatch.movement(hop.movementID, of: earlier, in: current),
              now != hop.movementID else { return }
        itinerary.selectedHop = hop.moved(to: now, stageID: hop.stageID)
        // A saved stage's ids are new with the analysis too, read in right after it: the stage in the same place.
        guard let stageID = hop.stageID, let index = recallRoutePartitions.first(where: { $0.revision.movementID == hop.movementID })?
            .stages.firstIndex(where: { $0.id == stageID }) else { return }
        Task { @MainActor [weak self] in
            guard let self, self.itinerary.selectedHop?.movementID == now, self.itinerary.selectedHop?.stageID == stageID,
                  let stages = self.recallRoutePartitions.first(where: { $0.revision.movementID == now })?.stages,
                  index < stages.count else { return }
            self.itinerary.selectedHop = hop.moved(to: now, stageID: stages[index].id)
        }
    }

    /// The hop 여행 > 선택한 이동 acts on: the selected hop when it is a move of the analysis the open trip
    /// shows, with its request in the plan now (nil for a move the plan leaves out). A saved stage or
    /// pinned route is reachable only through its request. An analysis waiting to be worked out again counts:
    /// a choice made on it is kept on the move and lands on the same move of the new one (`saveHopMode`).
    var selectedHopTarget: (movementID: UUID, request: RecallOnlineRoadPlan.Request?)? {
        guard let hop = itinerary.selectedHop, let workspace = tripWorkspace, !workspace.isHistorical,
              workspace.revision.trip.id == selectedTripID,
              workspace.analysis?.movements.contains(where: { $0.id == hop.movementID }) == true else { return nil }
        let request = hop.request(in: appleRecallDirections.plan?.requests ?? [])
        guard request != nil || hop.keepsModeInReview else { return nil }
        return (hop.movementID, request)
    }
    /// 여행 > 선택한 이동 > 이동 수단: the selected hop takes `mode` (nil: 모름) at once, as its "?" menu
    /// on the map does.
    /// The mode already in force is not saved again.
    /// A hop inside a run of flights the owner chose that meet takes it for every move of the run, as the
    /// run's one line in the itinerary does (`chooseRunMode`); so does a move of a ride or of a run the owner
    /// joined (`chooseLineMode`).
    func chooseSelectedHopMode(_ mode: TravelMode?) {
        guard let target = selectedHopTarget else { return }
        if let moves = selectedHopRunMoves(target) {
            chooseRunMode(mode, moves: moves)
            return
        }
        chooseLineMode(mode, movementID: target.movementID, request: target.request)
    }

    /// The moves of the itinerary's line on the ground (a ride or a run the owner joined, `RecallGroundLine`)
    /// that stands for the move `movementID` shown by `request`, each with its request in the plan now, and the
    /// move that heads the line; nil for a move of no such line.
    func groundLineMoves(movementID: UUID?, request: RecallOnlineRoadPlan.Request?)
        -> (line: RecallGroundLine, moves: [(movementID: UUID, request: RecallOnlineRoadPlan.Request?)])? {
        guard let movementID = request?.movementID ?? movementID,
              let line = groundLines.line(holding: movementID, requestID: request?.id) else { return nil }
        let requests = appleRecallDirections.plan?.requests ?? []
        var moves: [(movementID: UUID, request: RecallOnlineRoadPlan.Request?)] = []
        for member in line.members {
            // A request the plan no longer has leaves its move out: the line is laid out again with the plan.
            if let id = member.requestID {
                if let now = requests.first(where: { $0.id == id }) { moves.append((member.movementID, now)) }
            } else {
                moves.append((member.movementID, nil))
            }
        }
        guard !moves.isEmpty else { return nil }
        return (line: line, moves: moves)
    }
    /// A mode (nil: 모름) chosen for one move outside its itinerary line (a map's "?", 여행 > 선택한 이동): for
    /// every move of the line on the ground that stands for it, as that line's own menu saves it, so its legs
    /// keep agreeing; else for the move alone. The mode already in force is not saved again.
    func chooseLineMode(_ mode: TravelMode?, movementID: UUID?, request: RecallOnlineRoadPlan.Request?) {
        if let ground = groundLineMoves(movementID: movementID, request: request) {
            chooseRunMode(mode, moves: ground.moves)
            return
        }
        guard ownerHopMode(movementID: movementID, request: request) != mode else { return }
        chooseHopMode(mode, movementID: movementID, request: request)
    }
    /// A 기타 name chosen for one move outside its itinerary line: for every move of its line on the ground
    /// when each of them takes 기타 (`chooseRunOther`), else for the move alone.
    func chooseLineOther(_ name: String, movementID: UUID?, request: RecallOnlineRoadPlan.Request?) {
        guard lineTakesOther(movementID: movementID, request: request) else { return }
        if let ground = groundLineMoves(movementID: movementID, request: request) { chooseRunOther(name, moves: ground.moves); return }
        chooseHopOther(name, movementID: movementID, request: request)
    }
    /// Whether a move chosen outside its itinerary line can be 기타 (`takesOther`): with every move of its
    /// line on the ground, as that line's own menu offers it.
    func lineTakesOther(movementID: UUID?, request: RecallOnlineRoadPlan.Request?) -> Bool {
        guard Self.takesOther(request) else { return false }
        return groundLineMoves(movementID: movementID, request: request)?.moves.allSatisfy { Self.takesOther($0.request) } ?? true
    }
    /// The move whose itinerary row opens the 기타 field for a move chosen outside it: the head of its line on
    /// the ground, whose row stands for it, or the move itself.
    func otherFieldMove(movementID: UUID?, request: RecallOnlineRoadPlan.Request?) -> UUID? {
        groundLineMoves(movementID: movementID, request: request)?.line.head ?? request?.movementID ?? movementID
    }
    /// The mode the moves of a line on the ground agree on (nil where they do not, or none is chosen), or a
    /// lone move's own: what a menu outside the line checks.
    func lineHopMode(movementID: UUID?, request: RecallOnlineRoadPlan.Request?) -> TravelMode? {
        guard let ground = groundLineMoves(movementID: movementID, request: request) else { return ownerHopMode(movementID: movementID, request: request) }
        let modes = ground.moves.map { ownerHopMode(movementID: $0.movementID, request: $0.request) }
        return modes.allSatisfy { $0 == modes.first } ? modes.first ?? nil : nil
    }
    /// The 기타 name the moves of a line on the ground agree on, or a lone move's own.
    func lineHopName(movementID: UUID?, request: RecallOnlineRoadPlan.Request?) -> String? {
        guard let ground = groundLineMoves(movementID: movementID, request: request) else { return ownerHopName(movementID: movementID, request: request) }
        let names = ground.moves.map { ownerHopName(movementID: $0.movementID, request: $0.request) }
        return names.allSatisfy { $0 == names.first } ? names.first ?? nil : nil
    }
    /// Whether 여행 > 선택한 이동 > 모름으로 두기 has a choice to take back: the selected hop's own, or on a
    /// line on the ground any of its moves', as that line's own menu offers it though its moves disagree.
    var selectedHopLeavesUnknown: Bool {
        guard let target = selectedHopTarget else { return false }
        let moves = groundLineMoves(movementID: target.movementID, request: target.request)?.moves ?? [target]
        return moves.contains { ownerHopMode(movementID: $0.movementID, request: $0.request) != nil }
    }
    /// The selected hop's time: its request's, else its move's.
    private func selectedHopSpan(_ target: (movementID: UUID, request: RecallOnlineRoadPlan.Request?)) -> (start: Date, end: Date)? {
        target.request.map { (start: $0.start, end: $0.end) }
            ?? tripWorkspace?.analysis?.movements.first { $0.id == target.movementID }.map { (start: $0.start, end: $0.end) }
    }
    /// The moves of the run of joined flights the selected hop is one of; nil for a hop of no run. Only a hop
    /// that is one of the run's flights: a move between them the owner never chose is its own.
    private func selectedHopRunMoves(_ target: (movementID: UUID, request: RecallOnlineRoadPlan.Request?))
        -> [(movementID: UUID, request: RecallOnlineRoadPlan.Request?)]? {
        guard let span = selectedHopSpan(target), let run = appleRecallDirections.joinedFlight(over: span.start, span.end) else { return nil }
        let moves = runMoves(run, including: [target])
        return moves.contains(where: { $0.movementID == target.movementID && $0.request?.id == target.request?.id }) ? moves : nil
    }
    /// The selected hop when it can be 기타: kept in its move's review, and no flight of a joined run (whose
    /// one line chooses a flight for all its moves, never a move's own name). A move of a line on the ground
    /// can be 기타 when every move of the line can, as on the line itself.
    private var selectedOtherTarget: (movementID: UUID, request: RecallOnlineRoadPlan.Request?)? {
        guard let target = selectedHopTarget, selectedHopRunMoves(target) == nil,
              lineTakesOther(movementID: target.movementID, request: target.request) else { return nil }
        return target
    }
    /// The selected hop's mode now, checked in 여행 > 선택한 이동 > 이동 수단 (nil: none, or left unknown;
    /// `.unknown`: 기타, named by `selectedHopName`); for a move of a line on the ground, the one its moves agree on.
    var selectedHopMode: TravelMode? {
        selectedHopTarget.flatMap { lineHopMode(movementID: $0.movementID, request: $0.request) }
    }
    /// The selected hop's 기타 name now; nil unless its choice is 기타.
    var selectedHopName: String? {
        selectedHopTarget.flatMap { lineHopName(movementID: $0.movementID, request: $0.request) }
    }
    /// Whether the selected hop can be given a 기타 name: one whose mode is kept as its move's review.
    var selectedHopTakesOther: Bool { selectedOtherTarget != nil }
    /// 여행 > 선택한 이동 > 이동 수단 > a name used before: the selected hop is 기타 with it, at once.
    func chooseSelectedHopOther(_ name: String) {
        guard let target = selectedOtherTarget else { return }
        chooseLineOther(name, movementID: target.movementID, request: target.request)
    }
    /// 여행 > 선택한 이동 > 이동 수단 > 기타…: the selected hop's row comes into view, as the map's "?" shows
    /// it, and takes the name in place: for a move of a line on the ground, the row of the move heading it.
    func nameSelectedHopOther() {
        guard let target = selectedOtherTarget else { return }
        guard let span = selectedHopSpan(target),
              let field = otherFieldMove(movementID: target.movementID, request: target.request) else { return }
        recallRevealPiece = .init(span: DateInterval(start: span.start, end: max(span.start, span.end)), movementID: target.movementID)
        requestItineraryReveal()
        itinerary.namingOther = field
    }
    /// 여행 > 선택한 이동 > 경로 그리기: the selected hop's move, drawn by hand on its day map, as the hop
    /// row's own 경로 그리기 does; a route already drawn over it opens again to be changed. A move of a line on
    /// the ground is drawn over the line's whole time, as that line draws it.
    func drawSelectedHop() {
        guard let target = selectedHopTarget else { return }
        if let ground = groundLineMoves(movementID: target.movementID, request: target.request) {
            drawSpan(start: ground.line.span.start, end: ground.line.span.end, mode: selectedHopMode)
            return
        }
        guard let movement = tripWorkspace?.analysis?.movements.first(where: { $0.id == target.movementID }) else { return }
        drawHop(movementID: target.movementID, start: movement.start, end: movement.end, mode: selectedHopMode)
    }
    /// Whether 여행 > 선택한 이동 > 자동 경로로 되돌리기 has something the owner drew, pinned or staged on the selected
    /// hop to take back. A run of flights has none of its own: 모름으로 두기 takes its flights back.
    var selectedHopReverts: Bool {
        guard let target = selectedHopTarget, let span = selectedHopSpan(target), selectedHopRunMoves(target) == nil else { return false }
        return hopRevert(movementID: target.movementID, request: target.request, start: span.start, end: span.end) != nil
    }
    /// 여행 > 선택한 이동 > 자동 경로로 되돌리기, as the hop row's own item does it.
    func revertSelectedHop(undoManager: UndoManager?) {
        guard selectedHopReverts, let target = selectedHopTarget, let span = selectedHopSpan(target) else { return }
        revertHop(movementID: target.movementID, request: target.request, start: span.start, end: span.end, undoManager: undoManager)
    }

    /// What 자동 경로로 되돌리기 takes back on a hop: every part the owner set there, all in one step: a route
    /// drawn over it (the owner's, or an earlier pinned or hand-drawn one), the stages saved on its move and
    /// the mode the owner saved there. Nil when the owner drew, pinned or staged nothing there, and the item is
    /// not offered: a mode alone is what 모름으로 두기 takes back, and one item does it.
    struct HopRevert: OptionSet, Hashable {
        let rawValue: Int
        static let drawnRoute = HopRevert(rawValue: 1), stages = HopRevert(rawValue: 2), mode = HopRevert(rawValue: 4)
    }
    static let revertActionName = String(localized: "자동 경로로 되돌리기")
    nonisolated static func hopRevert(drawnRoute: Bool, savedStages: Bool = false, savedMode: Bool) -> HopRevert? {
        guard drawnRoute || savedStages else { return nil }
        var parts: HopRevert = []
        if drawnRoute { parts.insert(.drawnRoute) }
        if savedStages { parts.insert(.stages) }
        if savedMode { parts.insert(.mode) }
        return parts.isEmpty ? nil : parts
    }
    func hopRevert(movementID: UUID, request: RecallOnlineRoadPlan.Request?, start: Date, end: Date) -> HopRevert? {
        let drawn = ownerRoute(covering: start, end: end) != nil || hasEarlierDrawnRoute(start: start, end: end)
        let stages = recallRoutePartitions.contains { $0.revision.movementID == movementID }
        // A saved stage keeps its mode in its own composition, which goes back with the stages.
        let saved = Self.takesOther(request) && ownerHopMode(movementID: movementID, request: request) != nil
        return Self.hopRevert(drawnRoute: drawn, savedStages: stages, savedMode: saved)
    }
    /// The hop goes back to the automatic lines: everything the owner set on it is taken back at once (see
    /// `HopRevert`), and one ⌘Z puts all of it back, ⇧⌘Z takes it back again (`takeBackHop`).
    func revertHop(movementID: UUID, request: RecallOnlineRoadPlan.Request?, start: Date, end: Date, undoManager: UndoManager?) {
        guard let parts = hopRevert(movementID: movementID, request: request, start: start, end: end),
              let tripID = selectedTripID, let analysisID = tripWorkspace?.analysis?.id, session != nil else { return }
        let taken = HopRevertParts(tripID: tripID, analysisID: analysisID, movementID: movementID, start: start, end: end)
        taken.ownerRouteID = ownerRoute(covering: start, end: end)
        // A pin over stages goes with them, and must come back with them: it is looked for with the stages too.
        taken.looksForPins = !parts.isDisjoint(with: [.drawnRoute, .stages])
        taken.looksForStages = parts.contains(.stages)
        if parts.contains(.mode), let mode = ownerHopMode(movementID: movementID, request: request) {
            taken.mode = (mode, ownerHopName(movementID: movementID, request: request))
            taken.previewID = request?.id
        }
        takeBackHop(taken, undoManager: undoManager ?? NSApp?.mainWindow?.undoManager)
    }

    /// The open trip's "?" hops, the one list the maps and the itinerary both read (see
    /// `AppleRecallDirections.unknownHops`). A hop is not one while a stored route, a recorded track
    /// or a train ride is drawn over its time: the maps draw that instead of the directions' line.
    func unknownHops() -> (key: String, table: RecallUnknownHops.Table) {
        let directions = appleRecallDirections
        let state = recallMapState, rail = recallRailLines
        return directions.unknownHops(coversKey: "\(recallMapGeneration)") {
            let plan = directions.plan
            let layers = state.flatMap { $0.tripRevisionID == plan?.tripRevisionID && $0.analysisID == plan?.analysisID ? $0.map.layers : nil } ?? []
            return AppleRecallRouteLine.hopCovers(layers)
                + rail.filter { $0.end > $0.start && $0.geometry.count >= 2 }.map { (start: $0.start, end: $0.end) }
        }
    }
    /// The owner's choice for a "?" hop now: a mode tried or saved for its request, else the mode saved
    /// on its move; nil while it is left unknown.
    func ownerHopMode(movementID: UUID?, request: RecallOnlineRoadPlan.Request?) -> TravelMode? {
        if let request {
            let directions = appleRecallDirections
            return directions.modeOverrides[request.id] ?? directions.savingMode(request.id) ?? (request.humanSelectedMode ? request.mode : nil)
        }
        guard let movementID else { return nil }
        if let saving = hopModeSaves.saving(movementID) { return saving.mode }
        return hopModeHistory(movementID: movementID)?.current
    }
    /// The owner's 기타 name for a hop now (`RecallOtherMode`): the one being saved, else the one saved on
    /// its move; nil when its choice is anything else.
    func ownerHopName(movementID: UUID?, request: RecallOnlineRoadPlan.Request?) -> String? {
        guard let movementID = request?.movementID ?? movementID else { return nil }
        if let saving = hopModeSaves.saving(movementID) { return saving.name }
        guard ownerHopMode(movementID: movementID, request: request) == .unknown else { return nil }
        return hopModeHistory(movementID: movementID)?.currentName
    }
    /// Whether a hop can be 기타: a move the plan left out, or one whose request keeps its mode in the
    /// move's review. A saved stage and a pinned route keep a mode of their own, which has no name.
    nonisolated static func takesOther(_ request: RecallOnlineRoadPlan.Request?) -> Bool {
        request.map { $0.stageID == nil } ?? true
    }
    /// The owner names how a hop was travelled when the app has no mode for it (기타): saved at once on
    /// the move's review, as any mode is, so the plan draws it as a straight inferred line between its
    /// ends and ⌘Z and the hop's history take it back. The same name already in force saves nothing.
    func chooseHopOther(_ name: String, movementID: UUID?, request: RecallOnlineRoadPlan.Request?, undoManager: UndoManager? = nil) {
        guard let name = RecallOtherMode.normalized(name), Self.takesOther(request),
              let movementID = request?.movementID ?? movementID else { return }
        if itinerary.namingOther == movementID { itinerary.namingOther = nil }
        guard ownerHopMode(movementID: movementID, request: request) != .unknown
                || ownerHopName(movementID: movementID, request: request) != name else { return }
        saveHopMode(movementID: movementID, mode: .unknown, name: name, previewID: request?.id, undoManager: undoManager)
    }
    /// 기타 with a name on the line of a ride (`RecallItineraryGroups.rides`): the name is saved for each of
    /// its moves at once, as `chooseHopOther` saves it for one, so the legs keep agreeing and the ride stays one
    /// line. The saves are one ⌘Z step: they are registered in the same event.
    func chooseRunOther(_ name: String, moves: [(movementID: UUID, request: RecallOnlineRoadPlan.Request?)], undoManager: UndoManager? = nil) {
        for move in moves { chooseHopOther(name, movementID: move.movementID, request: move.request, undoManager: undoManager) }
    }
    /// The names the owner gave 기타 moves in this library, most recent first, each once: the quick
    /// choices of the "?" menu and of 여행 > 선택한 이동. Made again when a review is saved.
    var recentOtherNames: [String] {
        let reviews = snapshot?.trips.reviews ?? []
        let key = "\(reviews.count):\(reviews.last?.id.uuidString ?? "")"
        if let cached = itinerary.otherNames, cached.key == key { return cached.names }
        let names = RecallOtherMode.recentNames(reviews)
        itinerary.otherNames = (key, names)
        return names
    }

    /// The owner says how a "?" hop was travelled, from its badge on a map or its row in the itinerary.
    /// The hop is routed again with that mode at once, and the choice is saved where the plan reads it
    /// back (the move's review, its saved stage or its pinned route), so it stays when the trip is
    /// analysed again. A move the plan left out gets a request of its own from the saved mode. `nil`
    /// (모름으로 두기) takes back an earlier choice and leaves the hop unknown. Each is one ⌘Z step, named
    /// `actionName` when given (a run's 자동 경로로 되돌리기).
    func chooseHopMode(_ mode: TravelMode?, movementID: UUID?, request: RecallOnlineRoadPlan.Request?,
                       undoManager: UndoManager? = nil, actionName: String? = nil) {
        let directions = appleRecallDirections
        if let request {
            if let mode {
                // A walk, drive or ride has nothing to preview: its road is found on this Mac once saved.
                if ![.walking, .road, .cycling].contains(mode) { directions.setMode(mode, requestID: request.id) }
                saveSegmentMode(request, mode: mode, undoManager: undoManager)
            } else {
                directions.discardPreview(request.id)
                // A save still being written counts as the hop's choice: 모름 then saves the automatic one after it.
                if request.humanSelectedMode || directions.savingMode(request.id) != nil, request.stageID == nil {
                    saveHopMode(movementID: request.movementID, mode: nil, previewID: request.id, undoManager: undoManager, actionName: actionName)
                }
            }
            return
        }
        guard let movementID, mode != nil || hopModeHistory(movementID: movementID)?.current != nil else { return }
        saveHopMode(movementID: movementID, mode: mode, undoManager: undoManager, actionName: actionName)
    }

    /// The owner picks a mode on the one line of a run of flights that meet (`moves`, the run's moves the
    /// owner chose as flights): it is saved for each of them at once, as a "?" hop's choice is
    /// (`chooseHopMode`), so the run never stands half chosen and is drawn again as one flight or as the
    /// moves the new mode makes. A move that already has the mode is left as it is.
    /// The saves of the run's moves are one ⌘Z step: they are registered in the same event.
    func chooseRunMode(_ mode: TravelMode?, moves: [(movementID: UUID, request: RecallOnlineRoadPlan.Request?)],
                       undoManager: UndoManager? = nil, actionName: String? = nil) {
        for move in moves where ownerHopMode(movementID: move.movementID, request: move.request) != mode {
            chooseHopMode(mode, movementID: move.movementID, request: move.request, undoManager: undoManager, actionName: actionName)
        }
    }
    /// The moves a choice on a run's line is saved for: the run's moves the owner chose as flights (as
    /// `AppleRecallDirections` joins them), among `including` (the legs the line shows), the plan's requests in
    /// the run's time and the open trip's moves in it the plan leaves out. The moves between them the owner
    /// never chose stay as they are; with none chosen, the first of `including`.
    func runMoves(_ run: AppleRecallDirections.JoinedFlight,
                  including: [(movementID: UUID, request: RecallOnlineRoadPlan.Request?)]) -> [(movementID: UUID, request: RecallOnlineRoadPlan.Request?)] {
        func inRun(_ start: Date, _ end: Date) -> Bool { run.start <= start.addingTimeInterval(1) && end <= run.end.addingTimeInterval(1) }
        var result = including
        var requests = Set(result.compactMap { $0.request?.id }), movements = Set(result.filter { $0.request == nil }.map(\.movementID))
        let planned = appleRecallDirections.plan?.requests ?? []
        for request in planned where inRun(request.start, request.end) && requests.insert(request.id).inserted {
            result.append((request.movementID, request))
        }
        let plannedMoves = Set(planned.map(\.movementID))
        for movement in tripWorkspace?.analysis?.movements ?? [] where !plannedMoves.contains(movement.id) && inRun(movement.start, movement.end)
            && movements.insert(movement.id).inserted {
            result.append((movement.id, nil))
        }
        let chosen = result.filter { ownerHopMode(movementID: $0.movementID, request: $0.request) == .flight }
        return chosen.isEmpty ? Array(including.prefix(1)) : chosen
    }
    /// The mode a hop's row shows and the line beside it, as the map draws the move: the mode chosen or
    /// drawn (`current`, `drawn`), else what the map draws over it (`shown`, from `drawnHop`), else the
    /// app's first guess (`guess`, from `AppleRecallDirections.rowGuess`), else "?". The line is solid
    /// for a confirmed route, dashed for an inferred one and faint where nothing is drawn or the hop is
    /// one the directions left unconnected (`unconnected`).
    static func hopRow(current: TravelMode?, drawn: TravelMode?, shown: (mode: TravelMode, look: RecallHopLook)?,
                       guess: TravelMode?, unconnected: Bool) -> (mode: TravelMode, look: RecallHopLook) {
        let mode = current ?? shown?.mode ?? guess ?? .unknown
        let look: RecallHopLook
        if unconnected { look = .unknown }
        else if let shown, current == nil || current == shown.mode { look = shown.look }
        else if current != nil, current == drawn { look = .inferred }
        else { look = .unknown }
        return (mode, look)
    }

    /// How far the road the map draws over a move for `mode` (a walk, a ride by road or a bicycle) runs,
    /// walks at its ends included, for its itinerary line; nil where no such road is drawn (the line then says
    /// how far apart its ends are), for another mode, or where a route the owner drew speaks for the move.
    func drawnRoadMeters(movementID: UUID, start: Date, end: Date, mode: TravelMode) -> Double? {
        let road: RoadMode? = switch mode {
        case .walking: .walking
        case .road: .driving
        case .cycling: .cycling
        default: nil
        }
        guard let road, let layer = drawnRoadLayer(movementID: movementID, start: start, end: end, where: {
            $0.roadProposalID != nil && $0.roadMode == road }) else { return nil }
        return zip(layer.geometry, layer.geometry.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
    }

    /// The legs of a ride the map draws with a walk at an end (`AccessLegs.legs`): the owner's chosen ride or a guessed one, for its
    /// itinerary line; nil where the line has one leg to tell, or a route the owner drew speaks for the move.
    func accessLegs(movementID: UUID, start: Date, end: Date) -> [AccessLegs.Leg]? {
        guard let layer = drawnRoadLayer(movementID: movementID, start: start, end: end, where: { $0.roadTiming?.accessWalk != nil }),
              let walk = layer.roadTiming?.accessWalk else { return nil }
        let meters = zip(layer.geometry, layer.geometry.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
        let legs = AccessLegs.legs(meters: meters, walk: walk)
        return legs.count > 1 ? legs : nil
    }

    /// The road the map draws for one hop of a move (`matching`), from the analysis the hops are planned for:
    /// the one most of whose time is the hop's, so a hop never takes another leg's road or the whole move's.
    /// Nil where a route the owner drew speaks for the move.
    private func drawnRoadLayer(movementID: UUID, start: Date, end: Date, where matching: (RecallMapLayer) -> Bool) -> RecallMapLayer? {
        let plan = appleRecallDirections.plan
        guard ownerRoute(covering: start, end: end) == nil, let state = recallMapState,
              state.tripRevisionID == plan?.tripRevisionID, state.analysisID == plan?.analysisID else { return nil }
        func shared(_ layer: RecallMapLayer) -> TimeInterval { min(layer.end, end).timeIntervalSince(max(layer.start, start)) }
        return state.map.layers.filter { layer in
            guard layer.movementID == movementID, layer.kind != .sampleTrace, layer.geometry.count >= 2,
                  layer.start < end, layer.end > start, matching(layer) else { return false }
            return shared(layer) >= 0.8 * layer.end.timeIntervalSince(layer.start)
        }.max { shared($0) < shared($1) }
    }

    /// What the map draws over a move now (a stored route with its mode, a train ride or a flight), so its
    /// itinerary line shows the same mode and line. Nil when only a photo-order link or "?" stands there.
    func drawnHop(movementID: UUID, start: Date, end: Date) -> (mode: TravelMode, look: RecallHopLook)? {
        // A route the owner drew over the move speaks for it, as the map and the book draw it in place of
        // the automatic lines: the mode of its leg over the move, or unknown for a leg left unjoined.
        if let owner = ownerRoute(covering: start, end: end) {
            let legs = (recallMapState?.map.layers ?? []).filter { $0.ownerRouteID == owner }
            if let leg = legs.first(where: { $0.start < end && $0.end > start }) ?? legs.first {
                if leg.isUnconfirmedLink { return (.unknown, .unknown) }
                return (leg.travelMode ?? .unknown, leg.kind == .unreviewedHypothesis ? .inferred : .observed)
            }
        }
        let plan = appleRecallDirections.plan
        // An automatic road guess under a train ride is not drawn: the map draws the railway alone there.
        let rides = recallRailLines.filter { $0.end > $0.start }
        func underRide(_ layer: RecallMapLayer) -> Bool {
            layer.kind == .unreviewedHypothesis && rides.contains { $0.start <= layer.start.addingTimeInterval(60) && $0.end >= layer.end.addingTimeInterval(-60) }
        }
        if let state = recallMapState, state.tripRevisionID == plan?.tripRevisionID, state.analysisID == plan?.analysisID,
           let route = state.map.layers.first(where: { $0.movementID == movementID && $0.kind != .sampleTrace
               && $0.geometry.count >= 2 && $0.start < end && $0.end > start && ($0.travelMode != nil || $0.isUnreviewedFlightHop) && !underRide($0) }) {
            if route.isUnreviewedFlightHop { return (.flight, .inferred) }
            if let mode = route.travelMode { return (mode, route.kind == .unreviewedHypothesis ? .inferred : .observed) }
        }
        if recallRailLines.contains(where: { $0.movementID == movementID && $0.end > $0.start }) { return (.rail, .inferred) }
        // A move inside flights the owner chose that meet is part of the one flight the map draws over them.
        if plan?.flying.contains(movementID) == true || appleRecallDirections.joinedFlight(over: start, end) != nil { return (.flight, .inferred) }
        return nil
    }
    /// The mode of the road saved on this Mac (동선 계산 or an earlier choice) that the map draws over a
    /// planned hop's move; nil when none is saved for it.
    func savedRoadMode(_ request: RecallOnlineRoadPlan.Request) -> TravelMode? {
        let plan = appleRecallDirections.plan
        guard let state = recallMapState, state.tripRevisionID == plan?.tripRevisionID, state.analysisID == plan?.analysisID,
              let road = state.map.layers.first(where: { $0.movementID == request.movementID && $0.roadProposalID != nil &&
                  $0.geometry.count >= 2 && $0.start < request.end && $0.end > request.start })?.roadMode else { return nil }
        switch road {
        case .walking: return .walking
        case .cycling: return .cycling
        case .driving: return .road
        }
    }
    /// The walk, drive or ride the owner already saved for a planned hop, with no road of
    /// that mode saved for the analysis the map shows (an earlier search found none, or its area was
    /// added later): choosing it again searches once more, as the save did.
    func searchesRoadAgain(_ mode: TravelMode, _ request: RecallOnlineRoadPlan.Request) -> Bool {
        [.walking, .road, .cycling].contains(mode) && request.humanSelectedMode
            && mode == request.mode && request.stageID == nil && savedRoadMode(request) != mode
    }
    /// The owner picks a mode in a planned hop's row, and it is saved at once, as the "?" menu saves it.
    /// The mode already saved drops any preview, and a walk, drive or ride with no road yet is searched for
    /// again. A walk, drive or ride is found on this Mac once saved.
    func choosePlannedHopMode(_ mode: TravelMode, request: RecallOnlineRoadPlan.Request, undoManager: UndoManager? = nil) {
        let directions = appleRecallDirections
        guard [.walking, .road, .cycling].contains(mode) else {
            if mode == request.mode, request.humanSelectedMode, directions.savingMode(request.id) == nil {
                directions.discardPreview(request.id); return
            }
            directions.setMode(mode, requestID: request.id)
            saveSegmentMode(request, mode: mode, undoManager: undoManager)
            return
        }
        // While another save of this hop is written, the plan's request is behind: the choice is saved as made.
        guard mode == request.mode, request.humanSelectedMode, directions.savingMode(request.id) == nil else {
            saveSegmentMode(request, mode: mode, undoManager: undoManager); return
        }
        let again = searchesRoadAgain(mode, request)
        directions.discardPreview(request.id)
        if again, let tripID = selectedTripID { followSavedHopMode(movementID: request.movementID, mode: mode, tripID: tripID) }
    }

    /// The open trip's photos that can say where the traveller was (see
    /// `OffRoutePhotoSuggestion.witnesses`), read once per state of the trip's placements.
    func offRouteWitnesses() -> [(id: UUID, fix: OffRoutePhotoSuggestion.Fix)] {
        guard let workspace = tripWorkspace else { return [] }
        let kept = Set(photoPlacementChoices.filter { [.recorded, .confirmed].contains($0.value) }.keys)
        let excluded = mapAwayPhotoIDs
        let key = "\(workspace.revision.id):\(workspace.analysis?.id.uuidString ?? ""):\(workspace.photos.count):\(photoEstimates.count):\(impossiblePhotoIDs.count):\(trayPhotoIDs.map(\.uuidString).joined(separator: ",")):\(kept.count)"
        if let cached = Self.witnessCache, cached.key == key { return cached.value }
        // A photo of the 임시 보관함 is no reading either: its wrong place sets no other aside.
        let tray = Set(trayPhotoIDs)
        let recorded = workspace.photos.compactMap { photo -> PhotoFixFusion.Fix? in
            guard photo.locationBasis == .embedded, !tray.contains(photo.id), let time = photo.time, let coordinate = photo.coordinate else { return nil }
            let metadata = self.photo(photo.id)?.metadata
            return .init(id: photo.id, time: time, coordinate: coordinate, camera: metadata?.camera ?? "",
                accuracyMeters: metadata?.horizontalPositioningErrorMeters)
        }
        let located = workspace.photos.compactMap { photo -> (id: UUID, fix: OffRoutePhotoSuggestion.Fix)? in
            guard let time = photo.time, let coordinate = photo.coordinate else { return nil }
            return (photo.id, .init(time: time, coordinate: coordinate))
        }
        let value = OffRoutePhotoSuggestion.witnesses(recorded: recorded, located: located, estimates: photoEstimates,
            kept: kept, excluded: excluded)
        Self.witnessCache = (key, value)
        return value
    }
    private static var witnessCache: (key: String, value: [(id: UUID, fix: OffRoutePhotoSuggestion.Fix)])?
}


/// The modes a run's one line shows for the moves it stands for (`ArchiveStore.runMoves`): a mode tried on any
/// of them waits to be saved there, so 저장 stays in reach after a leg tried on its own row joined the run; the
/// mode chosen, saved or drawn is the run's only when every move agrees.
struct RecallRunModes: Equatable {
    var current: TravelMode?, unsaved: TravelMode?, saved: TravelMode?, drawn: TravelMode?

    static func combine(_ members: [RecallRunModes]) -> RecallRunModes {
        func agreed(_ value: (RecallRunModes) -> TravelMode?) -> TravelMode? {
            guard let first = members.first.flatMap(value), members.allSatisfy({ value($0) == first }) else { return nil }
            return first
        }
        return RecallRunModes(current: agreed(\.current), unsaved: members.lazy.compactMap(\.unsaved).first,
                              saved: agreed(\.saved), drawn: agreed(\.drawn))
    }
}
