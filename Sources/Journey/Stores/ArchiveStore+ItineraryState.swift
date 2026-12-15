import SwiftUI
import ImageIO
import JourneyCore

/// How the itinerary shows a photo group: one large photo above a strip of the group, or every photo
/// of the group large, one after another down the itinerary.
enum RecallItineraryPhotoLayout: String, CaseIterable, Identifiable {
    case preview, continuous
    static let defaultsKey = "recall.itinerary.photoLayout"
    var id: String { rawValue }
    var title: String {
        switch self { case .preview: String(localized: "큰 사진 + 목록"); case .continuous: String(localized: "모든 사진 크게 이어 보기") }
    }
}

/// Which points a route runs between in the itinerary: the big places, with the photos taken on the way
/// folded into each move, or every photo its own point (each move's photos unfolded).
enum RecallRoutePoints: String, CaseIterable, Identifiable {
    case places, photos
    static let defaultsKey = "recall.itinerary.routePoints"
    var id: String { rawValue }
    var title: String {
        switch self { case .places: String(localized: "큰 장소마다"); case .photos: String(localized: "사진마다") }
    }
}

/// What the itinerary keeps for the open trip: the days the owner put photos in, the photos ⌘-picked
/// to drag together, and which of the map's photo requests it already answered.
@MainActor @Observable final class RecallItineraryState {
    fileprivate(set) var tripID: UUID?
    @ObservationIgnored fileprivate var loadedRevisionID: UUID?
    /// Photo → the day (`TripRecallDay.id`) the owner put it in, for photos not shown on their capture day.
    fileprivate(set) var dayPlacements: [UUID: String] = [:]
    /// Photos ⌘-picked in the itinerary's own photo groups.
    var picked: Set<UUID> = []
    /// 옮기기 상태 in the itinerary: the photos being moved and the gap they would land in.
    let moving = ItineraryMoveState()
    /// 새 묶음: the photos a new block would hold, while the owner chooses them.
    let newRun = ItineraryNewRunStep()
    /// The photos the itinerary marks as picked: while a new block's photos are chosen, those.
    var shownPicked: Set<UUID> { newRun.isActive ? newRun.rangeSet : picked }
    /// Photos on their way out of the trip: the itinerary leaves them out at once, before the trip is
    /// saved without them.
    var leaving: Set<UUID> = []
    /// Days whose route is worked out again once photos stop leaving or coming back: changes in a row
    /// make one pass per day.
    @ObservationIgnored var daysToRecalculate: [String: (tripID: UUID, day: TripRecallDay)] = [:]
    /// Photos whose moves are worked out again beside those days (a time, place or tray edit, a received
    /// photo's decision), with the times a retime moved them from: edits in a row make one pass, not one each.
    @ObservationIgnored var photosToRecalculate: (tripID: UUID, photos: Set<UUID>, previousTimes: [Date])?
    /// Whether a change waiting there put a position on the map (an edited time or place, a place stop): the
    /// airports collected for the trip are then looked for again.
    @ObservationIgnored var queuedPassAddsPositions = false
    /// Saved hops whose road and train follow-up was stopped by newer route work: they are followed again,
    /// on the same moves in the newest analysis, once that work and the passes queued with it have run.
    @ObservationIgnored var followsToResume: [HopModeSaves.Follow] = []
    @ObservationIgnored var recalculation: Task<Void, Never>?
    /// Whether route work waits in the queue `ArchiveStore.recalculateSoon` drains.
    var hasQueuedRouteWork: Bool { !daysToRecalculate.isEmpty || photosToRecalculate != nil || !followsToResume.isEmpty }
    /// Photos taken out or put back while the last change is still saved: they wait together and are saved
    /// in one change once that work ends, not one whole save and analysis each.
    @ObservationIgnored var waitingMembership: WaitingMembership?
    /// By request: the last mode chosen on a pinned route or a saved stage while the trip's route work runs.
    /// It is saved once that work ends; an earlier choice of the same hop still waiting then gives way to it.
    @ObservationIgnored var waitingRouteModes: [String: UUID] = [:]
    /// The days that pass is working out now (`recalculateMovesWithoutRoad`): another photo taken out or put
    /// back stops it and recalculates them with its own days, in one pass.
    @ObservationIgnored var recalculatingDays: (tripID: UUID, days: [TripRecallDay], keepsAirports: Bool)?
    /// By trip: what its last train and airport pass over the whole trip still covers (`TripWidePass`).
    @ObservationIgnored var tripWidePasses: [UUID: TripWidePass] = [:]
    /// While a photo is taken out or put back, from its save until the new analysis stands: a route run behind
    /// the screen does not show the trip meanwhile, as it would with every road hidden.
    @ObservationIgnored var membershipChanging = false
    /// The open trip's counts (`ArchiveStore.prepareTripStatistics`), with the inputs they were made from.
    var statistics: TripStatistics?
    /// The trip `statistics` were made for.
    @ObservationIgnored var statisticsTripID: UUID?
    @ObservationIgnored var statisticsKey: String?
    @ObservationIgnored var statisticsTask: Task<Void, Never>?
    /// `ArchiveStore.itineraryReviews`, kept with the state of the reviews it was made from.
    @ObservationIgnored var reviewsByMove: (key: String, table: [UUID: [TripReviewRevision]])?
    /// The map's last photo request the list of days already brought into view, so a list built again
    /// (another tab, scrolled back) does not jump to it a second time.
    @ObservationIgnored var answeredDayFocus: UUID?
    /// The same for the day rows, by the list that answered (see `RecallRevealLedger`): the map's photo
    /// requests, and its requests to show a move or place.
    @ObservationIgnored var rowFocus = RecallRevealLedger()
    @ObservationIgnored var rowReveal = RecallRevealLedger()
    /// The row the map last sent the owner to, lit for a moment so it can be found even when the list
    /// did not need to move.
    var litRow: String?
    /// The itinerary block (`RecallItineraryBlocks`) photos are dragged over, by its key: the whole block
    /// shows where they would go. Each piece of the block reports itself, so leaving one piece for the
    /// next of the same block keeps it lit.
    var blockDrop: Set<String> = []
    @ObservationIgnored var litRowFading: Task<Void, Never>?
    /// The hop the map last sent the owner to, kept selected after its row's light fades: what 여행 >
    /// 선택한 이동 acts on. Another day, trip or photo chosen clears it, and so does a place the map opens.
    /// The hop and the 기타 field follow the same move into a new analysis (`ArchiveStore.followItinerarySelection`).
    var selectedHop: RecallSelectedHop?
    /// The move whose row shows a field for the name of a 기타 mode (`RecallOtherMode`), wherever 기타…
    /// was chosen: its row, its "?" on a map or 여행 > 선택한 이동. Return saves, Escape closes it. Another
    /// day, trip, photo or analysis chosen clears it; a new analysis worked out meanwhile does not.
    var namingOther: UUID? {
        didSet { if namingOther != otherDraft?.movementID { otherDraft = nil } }
    }
    /// The move end whose place field is open in its header (출발/도착 위치 바꾸기); cleared as `namingOther` is.
    var editingHopEnd: RecallHopEndTarget?
    /// The name typed so far in the 기타 field, by its move: the row is shown anew when its move gets a new
    /// id, and the field there takes the text back.
    @ObservationIgnored var otherDraft: (movementID: UUID, text: String)?
    /// `ArchiveStore.recentOtherNames`, kept with the state of the reviews it was made from.
    @ObservationIgnored var otherNames: (key: String, names: [String])?
    /// Reads a lit row's key as a hop of the open trip's plan (set by the store).
    @ObservationIgnored var resolveHop: (String) -> RecallSelectedHop? = { RecallSelectedHop(row: $0, requests: []) }
    func light(_ row: String) {
        litRowFading?.cancel()
        selectedHop = resolveHop(row)
        // A 기타 name field asked for another move closes: only its own move's row keeps it open.
        if let naming = namingOther, selectedHop?.movementID != naming { namingOther = nil }
        litRow = row
        litRowFading = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, let self, self.litRow == row else { return }
            withAnimation(.easeOut(duration: 0.6)) { self.litRow = nil }
        }
    }
    /// A day record being opened again for an undo or redo of its edits.
    @ObservationIgnored weak var reopening: JournalEditorDraft?
    /// Treats the map's requests made so far as answered: the owner scrolled the itinerary since, and a
    /// day or row built later must not jump to them.
    func expireRequests(focus: UUID?, reveal: UUID?) {
        if let focus { answeredDayFocus = focus }
        rowFocus.expire(focus)
        rowReveal.expire(reveal)
    }
    /// The photo a ⇧-click picks from: the last one ⌘- or ⇧-clicked.
    @ObservationIgnored private(set) var pickAnchor: UUID?
    func togglePick(_ id: UUID) {
        if !picked.insert(id).inserted { picked.remove(id) }
        pickAnchor = id
    }
    /// ⇧-click: every photo from the anchor to `id` in the day's order is picked, as in Finder. With no
    /// anchor in this day it picks just `id`.
    func pickRange(to id: UUID, in order: [UUID]) {
        guard let anchor = pickAnchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) else {
            picked.insert(id); pickAnchor = id; return
        }
        picked.formUnion(order[min(a, b)...max(a, b)])
    }
    /// Previews decoded at the size the itinerary shows them.
    @ObservationIgnored fileprivate let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>(); cache.totalCostLimit = 192 << 20
        return cache
    }()
}

/// A hop of the itinerary the owner selected, by its row key ("hop:" + the hop's id + "@" + its day).
/// It names the move (and the stage or pinned route) rather than only the row: the row's request is
/// made again, under a new key, once its mode is saved, and the selection must outlive that.
struct RecallSelectedHop: Equatable {
    private(set) var row: String
    let day: String
    private(set) var movementID: UUID
    /// The stage of the move the hop draws, for a move the owner split into stages.
    private(set) var stageID: UUID?

    /// Nil for a row that is no hop, or a hop whose request is not in `requests`.
    init?(row: String, requests: [RecallOnlineRoadPlan.Request]) {
        guard row.hasPrefix("hop:"), let at = row.lastIndex(of: "@") else { return nil }
        let hop = row[row.index(row.startIndex, offsetBy: 4)..<at], day = String(row[row.index(after: at)...])
        guard !hop.isEmpty, !day.isEmpty else { return nil }
        self.row = row; self.day = day
        if hop.hasPrefix("open:") {
            guard let id = UUID(uuidString: String(hop.dropFirst(5))) else { return nil }
            movementID = id; stageID = nil
        } else {
            guard let request = requests.first(where: { $0.id == hop }) else { return nil }
            movementID = request.movementID; stageID = request.stageID
        }
    }

    /// The hop's request in `requests` now: the one for the same move, stage and kind of route. Nil for a
    /// move the plan leaves out.
    func request(in requests: [RecallOnlineRoadPlan.Request]) -> RecallOnlineRoadPlan.Request? {
        requests.first { $0.movementID == movementID && $0.stageID == stageID }
    }
    /// A hop whose mode is kept as the move's review (not a saved stage): its mode can
    /// be saved without a request, and undone.
    var keepsModeInReview: Bool { stageID == nil }
    /// The same hop on its move in a newer analysis, and on the stage in the same place of that move.
    func moved(to movementID: UUID, stageID: UUID?) -> RecallSelectedHop {
        var hop = self
        if row.hasPrefix("hop:open:") { hop.row = "hop:open:\(movementID.uuidString)@\(day)" }
        hop.movementID = movementID; hop.stageID = stageID
        return hop
    }
}

/// Which keys (rows, photos) are on screen in the itinerary's scroll view right now. A plain object, so
/// scrolling updates it without redrawing the day.
final class RecallOnScreen {
    var keys = Set<String>()
    /// The top of the scroll view the day's pinned header covers: what is under it is not on screen.
    var topInset: CGFloat = 0
}

private struct RecallOnScreenKey: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: RecallOnScreen? = nil
}
extension EnvironmentValues {
    var recallOnScreen: RecallOnScreen? {
        get { self[RecallOnScreenKey.self] }
        set { self[RecallOnScreenKey.self] = newValue }
    }
}

extension View {
    /// Notes in `onScreen` whether this view shows enough of itself in the enclosing scroll view, below
    /// the top `topInset` the pinned header covers (by default the one `onScreen` keeps), that bringing it
    /// into view would move something the owner can already see (see `RecallVisibility`). A lazy stack
    /// tears down what scrolled far away without a last geometry change, so it leaves then too.
    func recallOnScreen(_ key: String, in onScreen: RecallOnScreen?, topInset: CGFloat? = nil) -> some View {
        let inset = topInset ?? onScreen?.topInset ?? 0
        return onGeometryChange(for: Bool.self) { proxy in
            guard let bounds = proxy.bounds(of: .scrollView) else { return false }
            return RecallVisibility.shows(size: proxy.size, in: bounds, topInset: inset)
        } action: { visible in
            if visible { onScreen?.keys.insert(key) } else { onScreen?.keys.remove(key) }
        }
        .onDisappear { onScreen?.keys.remove(key) }
    }
    /// Sets `near` once this view comes within a screen of what the enclosing vertical scroll view shows
    /// (at once where there is none), so a photo is decoded only as the owner gets close to it: a day
    /// builds all its rows, and would otherwise decode every photo of them at once. Once near, the view
    /// stops watching, since every watch left in the day runs on each frame of scrolling. With
    /// `whileNear`, `near` turns false again far away, for what costs the scrolling to keep built.
    @ViewBuilder func recallNearScreen(_ near: Binding<Bool>, whileNear: Bool = false) -> some View {
        if whileNear {
            onGeometryChange(for: Bool.self, of: recallIsNear) { if near.wrappedValue != $0 { near.wrappedValue = $0 } }
        } else {
            background {
                if !near.wrappedValue {
                    Color.clear.onGeometryChange(for: Bool.self, of: recallIsNear) { if $0 { near.wrappedValue = true } }
                }
            }
        }
    }
}

/// Whether the view `proxy` measures is within a screen of what its vertical scroll view shows; true
/// where there is none.
private func recallIsNear(_ proxy: GeometryProxy) -> Bool {
    guard let bounds = proxy.bounds(of: .scrollView(axis: .vertical)) else { return true }
    return RecallVisibility.isNear(size: proxy.size, in: bounds)
}

extension ArchiveStore {
    /// The open trip's day placements; empty until read, and for any other trip.
    var itineraryDayPlacements: [UUID: String] {
        itinerary.tripID != nil && itinerary.tripID == tripWorkspace?.revision.trip.id ? itinerary.dayPlacements : [:]
    }
    /// The owner put this photo in a day its capture time does not fall on: its time there is uncertain.
    func isPlacedInOtherDay(_ id: UUID) -> Bool {
        // Looked up first, so most photos never read (or copy) the trip's workspace.
        guard itinerary.dayPlacements[id] != nil else { return false }
        return itinerary.tripID != nil && itinerary.tripID == tripWorkspace?.revision.trip.id
    }

    /// The photos the itinerary shows in `day`: those taken that day, less those the owner put in another
    /// day, and those the owner put in it. One pass over the trip's photos.
    func itineraryPhotos(of day: TripRecallDay, in workspace: TripWorkspace) -> [TripPhotoMoment] {
        let placements = itinerary.tripID == workspace.revision.trip.id ? itinerary.dayPlacements : [:]
        let leaving = itinerary.leaving
        // Times written in place and not yet read back: the open trip's itinerary shows them at once.
        let photos = workspace.isHistorical || workspace.revision.trip.id != tripWorkspace?.revision.trip.id
            ? workspace.photos : inPlaceEdits.shown(workspace.photos)
        if placements.isEmpty { return photos.filter { $0.time.map(day.contains) == true && !leaving.contains($0.id) } }
        return photos.filter { PhotoDayPlacements.shows(photoID: $0.id, time: $0.time, in: day, placements: placements) && !leaving.contains($0.id) }
    }

    /// Capture times of the photos `day` keeps (shown in it, or hidden from it): the order its photo
    /// blocks follow. A photo of its record shown on another day has none here, so it never stands
    /// inside one of this day's blocks.
    func runTimes(for day: TripRecallDay, in workspace: TripWorkspace) -> [UUID: Date] {
        Dictionary(itineraryPhotos(of: day, in: workspace).compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }
    /// The same for the day of the open trip a day record belongs to.
    func runTimes(for record: JournalDay) -> [UUID: Date]? {
        guard let workspace = tripWorkspace, workspace.revision.trip.id == record.tripID,
              let day = (try? recallDays(for: workspace))?.first(where: { $0.id == record.day }) else { return nil }
        return runTimes(for: day, in: workspace)
    }

    /// Reads the open trip's day placements once per trip revision.
    func loadItineraryDayPlacements(for workspace: TripWorkspace) async {
        guard let session, itinerary.loadedRevisionID != workspace.revision.id else { return }
        let tripID = workspace.revision.trip.id
        itinerary.loadedRevisionID = workspace.revision.id
        do {
            let stored = try await session.photoDayPlacements(tripID: tripID)
            guard tripWorkspace?.revision.trip.id == tripID else { return }
            if itinerary.tripID != tripID { itinerary.picked = []; itinerary.moving.end(); itinerary.newRun.cancel() }
            itinerary.dayPlacements = PhotoDayPlacements.valid(stored, days: (try? recallDays(for: workspace)) ?? [])
            itinerary.tripID = tripID
        } catch {
            itinerary.loadedRevisionID = nil
            reportOnStatusLine("직접 옮긴 날을 읽지 못했습니다", error)
        }
    }

    /// What dropping photos `ids` on `day` would change: photo → its new day (nil: back to its capture
    /// day). Empty when they are all shown in that day already, or the trip cannot be changed. A photo the
    /// owner put in a block of a day record stays with that block (`keepingBlocks`): the record holds it,
    /// and only the record of its capture day can, so moving it would show it twice.
    func itineraryMoves(_ ids: [UUID], to day: TripRecallDay, keepingBlocks: Bool = true) -> [UUID: String?] {
        guard !ids.isEmpty, let workspace = tripWorkspace, !workspace.isHistorical, itinerary.tripID == workspace.revision.trip.id else { return [:] }
        let wanted = Set(ids)
        return PhotoDayPlacements.changes(moving: workspace.photos.filter { wanted.contains($0.id) }, to: day, placements: itinerary.dayPlacements,
            held: keepingBlocks ? blockPhotoIDs(among: wanted, tripID: workspace.revision.trip.id) : [])
    }
    /// Which of `ids` the owner put in a block of one of the trip's day records (the one being written as
    /// it is now). One pass over the trip's records per drop, never per row.
    func blockPhotoIDs(among ids: Set<UUID>, tripID: UUID) -> Set<UUID> {
        let open = journalEditorDraft.flatMap { $0.day.tripID == tripID ? $0 : nil }
        var held = open.map { JournalItineraryLayout(cells: $0.notebookEditingCells).claimedPhotoIDs.intersection(ids) } ?? []
        for record in journalState?.days ?? [] where record.tripID == tripID && record.id != open?.day.id {
            guard let cells = journalState?.revision(for: record.id)?.cells, cells.contains(where: { !$0.photoIDs.isEmpty && !$0.isItineraryPhotos }) else { continue }
            held.formUnion(JournalItineraryLayout(cells: cells).claimedPhotoIDs.intersection(ids))
        }
        return held
    }

    /// Puts photos dropped on `day` in that day of the itinerary (a photo taken that day goes back to it).
    /// False when nothing changes, so the drop can mean something else there. Photos held by a block stay
    /// where they are, and the status line says why.
    @discardableResult
    func moveItineraryPhotos(_ ids: [UUID], to day: TripRecallDay, undoManager: UndoManager?) -> Bool {
        let changes = itineraryMoves(ids, to: day)
        let held = itineraryMoves(ids, to: day, keepingBlocks: false).count - changes.count
        let note = held > 0 ? String(localized: "묶음에 넣은 사진 \(String(describing: held))장은 그 날에 둡니다 · 일정으로 되돌린 뒤 옮기세요") : ""
        guard !changes.isEmpty else {
            if held > 0 { status = note }
            return held > 0
        }
        var previous: [UUID: String?] = [:]
        for id in changes.keys { previous[id] = .some(itinerary.dayPlacements[id]) }
        placeItineraryPhotos(changes, undo: previous, dayNumber: day.number, note: note, undoManager: undoManager)
        itinerary.picked.subtract(changes.keys)
        return true
    }

    /// 원래 날로 되돌리기: photos the owner put in another day go back to the day they were taken on, in
    /// one undo step. The only way a photo moved to another day comes back now that photos no longer
    /// move days; a photo taken outside every day of the trip stays where it is shown.
    @discardableResult
    func returnToCaptureDay(_ ids: [UUID], undoManager: UndoManager?) -> Bool {
        guard let workspace = tripWorkspace, !workspace.isHistorical, itinerary.tripID == workspace.revision.trip.id,
              let days = try? recallDays(for: workspace) else { return false }
        let placed = Set(ids.filter(isPlacedInOtherDay))
        guard !placed.isEmpty else { return false }
        var changes: [UUID: String?] = [:], previous: [UUID: String?] = [:]
        for photo in workspace.photos where placed.contains(photo.id) {
            guard let time = photo.time, TripRecallDay.index(containing: time, in: days) != nil else { continue }
            changes[photo.id] = .some(nil)
            previous[photo.id] = .some(itinerary.dayPlacements[photo.id])
        }
        guard !changes.isEmpty else { return false }
        placeItineraryPhotos(changes, undo: previous, dayNumber: nil, undoManager: undoManager)
        undoManager?.setActionName(String(localized: "원래 날로 되돌리기"))
        itinerary.picked.subtract(changes.keys)
        return true
    }

    private func placeItineraryPhotos(_ changes: [UUID: String?], undo previous: [UUID: String?], dayNumber: Int?, note: String = "",
                                      undoManager: UndoManager?) {
        guard let session, let tripID = tripWorkspace?.revision.trip.id, itinerary.tripID == tripID else { return }
        // Both days redraw at once; the record follows.
        for (id, dayID) in changes { itinerary.dayPlacements[id] = dayID }
        let uncertain = changes.values.filter { $0 != nil }.count
        // Registered now, inside the drop, undo or redo itself, so ⌘Z and ⇧⌘Z step back and forth.
        // Undo puts the photos back where they were; redoing that names the day again.
        undoManager?.registerUndo(withTarget: self) { store in
            store.placeItineraryPhotos(previous, undo: changes, dayNumber: dayNumber == nil ? store.dayNumber(of: previous) : nil, undoManager: undoManager)
        }
        undoManager?.setActionName(String(localized: "다른 날로 옮기기"))
        let decidedAt = Date()
        Task { [weak self] in
            do {
                try await session.placePhotosInDays(changes, tripID: tripID, decidedAt: decidedAt)
                guard let self else { return }
                if let dayNumber {
                    self.status = String(localized: "\(String(describing: AppLanguage.photos(changes.count, prefixed: true)))을 \(String(describing: dayNumber))일차로 옮겼습니다")
                        + (uncertain > 0 ? String(localized: " · 촬영 시각과 다른 날이라 시각을 불확실로 둡니다") : "") + String(localized: " · ⌘Z로 되돌리기") + (note.isEmpty ? "" : " · " + note)
                } else { self.status = String(localized: "\(String(describing: AppLanguage.photos(changes.count, prefixed: true)))을 원래 날로 되돌렸습니다.") }
            } catch {
                guard let self, self.itinerary.tripID == tripID else { return }
                for (id, dayID) in previous { self.itinerary.dayPlacements[id] = dayID }
                self.reportOnStatusLine("사진을 다른 날로 옮기지 못했습니다", error)
            }
        }
    }
    /// The day number a redo puts photos back in, for its status line.
    private func dayNumber(of changes: [UUID: String?]) -> Int? {
        guard let workspace = tripWorkspace, let dayID = changes.values.compactMap({ $0 }).first else { return nil }
        return (try? recallDays(for: workspace))?.first { $0.id == dayID }?.number
    }

    /// A day's record steps aside, saved, for another day's: its edits stay undoable, and undoing or
    /// redoing one opens it again.
    func parkItineraryJournal(_ draft: JournalEditorDraft) {
        draft.reopen = { [weak self] in self?.reopenItineraryJournal($0) }
    }
    /// Opens a record that stepped aside again, once the record open now is saved, so the undo or redo
    /// that asked for it shows (and saves) where it is written. The undo itself changes the record at
    /// once; it shows as soon as the record is open. A record saved elsewhere since is not reopened.
    private func reopenItineraryJournal(_ draft: JournalEditorDraft) {
        guard let session, journalEditorDraft !== draft, itinerary.reopening !== draft else { return }
        itinerary.reopening = draft
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.itinerary.reopening === draft { self.itinerary.reopening = nil } }
            while self.journalSaving { try? await Task.sleep(for: .milliseconds(50)) }
            if let open = self.journalEditorDraft, open !== draft {
                guard !open.hasInvalidNotebookEdits, !self.showsJournalCloseConfirmation else { return }
                if open.isDirty { self.saveJournalEditor() }
                while self.journalSaving { try? await Task.sleep(for: .milliseconds(50)) }
                guard self.journalEditorDraft === open, !open.isDirty else { return }
                self.parkItineraryJournal(open)
            }
            guard self.session === session, self.navigation == "trips", self.selectedTripID == draft.day.tripID,
                  self.journalState?.revision(for: draft.day.id)?.id == draft.baseline.id else {
                draft.reopen = nil
                self.status = String(localized: "그 날의 기록이 그사이 바뀌어 실행 취소를 이어 가지 않았습니다.")
                return
            }
            draft.reopen = nil
            self.journalEditorDraft = draft; self.journalRecoveryDraft = draft; self.journalError = ""
            if let workspace = try? await session.journalWorkspace(journalID: draft.day.id), self.journalEditorDraft === draft {
                self.journalWorkspace = workspace
            }
        }
    }

    /// The photo's preview decoded at `pixels` on its long side, the size the itinerary draws it.
    func itineraryImage(_ photo: PhotoRecord, pixels: Int) async -> NSImage? {
        let key = "\(photo.id.uuidString):\(pixels):\(previewRevision)" as NSString
        if let cached = itinerary.images.object(forKey: key) { return cached }
        guard let session else { return nil }
        let id = photo.id
        let decoded = await Task.detached(priority: .userInitiated) { () -> DecodedImage? in
            guard let data = session.thumbnailData(for: id), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceShouldCacheImmediately: true]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(DecodedImage.init)
        }.value
        guard let image = decoded?.image else { return nil }
        let result = NSImage(cgImage: image, size: .zero)
        itinerary.images.setObject(result, forKey: key, cost: image.width * image.height * 4)
        return result
    }
}

/// A decoded preview handed from a background task to the main actor; a CGImage is not changed after it is made.
struct DecodedImage: @unchecked Sendable { let image: CGImage }

/// Photos of one trip taken out or put back while other work runs, in the order the owner made the
/// changes: they wait together and are saved as one change once that work ends (`changeTripMembership`).
struct WaitingMembership {
    let tripID: UUID
    var changes: [MembershipChange] = []

    /// The trip's photos once every waiting change is made, in order: a photo waiting to leave can be
    /// put back, and one waiting to come back can be taken out again.
    func photos(from trip: Set<UUID>) -> Set<UUID> {
        changes.reduce(trip) { $0.subtracting($1.removed).union($1.added) }
    }
    /// The photos some waiting change takes out.
    var removing: Set<UUID> { changes.reduce(into: []) { $0.formUnion($1.removed) } }
    /// Every change's days, once each.
    var days: [TripRecallDay] {
        var byID: [String: TripRecallDay] = [:]
        for change in changes { for day in change.days { byID[day.id] = day } }
        return byID.values.sorted { $0.id < $1.id }
    }
    /// The oldest analysis an undo among the changes was made from: undos come newest first, so the
    /// last one waiting usually goes furthest back, and its analysis has the moves the photos bring back.
    var roadsFrom: AnalysisMark? { changes.compactMap(\.roadsFrom).min { $0.made < $1.made } }
    /// Takes the change `undo` belongs to out of the queue; false when it no longer waits there.
    mutating func takeOut(_ undo: MembershipUndo) -> MembershipChange? {
        guard let index = changes.firstIndex(where: { $0.undo === undo }) else { return nil }
        return changes.remove(at: index)
    }
}

/// One change of the open trip's photos: the photos it takes out and puts back, their days, the day
/// records an undo gives their photos back to, and the analysis whose roads the moves it brings back had.
/// `landed` hears whether it was saved; `undo` is the undo the owner already has for it.
struct MembershipChange {
    var removed: Set<UUID>
    var added: Set<UUID>
    var days: [TripRecallDay]
    var journals: [JournalPhotoRemoval] = []
    var roadsFrom: AnalysisMark? = nil
    var landed: MembershipLanding? = nil
    var undo: MembershipUndo? = nil
}

/// An analysis named by an undo, with when it was made, so the oldest of several can be chosen.
struct AnalysisMark: Equatable {
    let id: UUID
    let made: Date
}

/// The undo of a photo change registered the moment the owner made it, while the change itself still
/// waits for other work: ⌘Z then takes back that change and not an earlier one. What the undo needs once
/// the change is saved (the day records it rewrote, the analysis before it) is filled in then.
@MainActor final class MembershipUndo {
    enum State { case waiting, saving, saved, dropped }
    var state = State.waiting
    var removals: [JournalPhotoRemoval] = []
    var before: AnalysisMark?
}

/// ⌘Z pressed while the change it takes back is still being saved: the photos go back once it is
/// (`putBack`, the change that takes them back and its undo, which redo takes back), unless redo came first
/// (`cancelled`).
@MainActor final class DelayedTakeBack {
    var putBack: (undo: MembershipUndo, change: MembershipChange)?
    var cancelled = false
}

/// What a trip's last train and airport pass over the whole trip still covers: the analysis whose rides were
/// all looked for, the days whose rides are still to be looked at again (an analysis worked out from it since
/// for a change on those days, the other days' rides carried along by `carryRecallRailLines`), and whether
/// the airports collected then still hold (no photo has been put back since). A calculation of some days or
/// photos looks only at what changed when its analysis is covered; any other looks at the whole trip, so no
/// ride or airport is left missing when a whole-trip run was stopped before those steps.
struct TripWidePass: Equatable {
    var analysisID: UUID
    var days: [TripRecallDay] = []
    var airportsHold = true

    /// The pass for `next`, an analysis worked out from `previous` for a change on `days`; nil when this
    /// pass does not cover `previous`.
    func following(from previous: UUID, to next: UUID, days changed: [TripRecallDay], addsPositions: Bool) -> TripWidePass? {
        guard analysisID == previous else { return nil }
        return TripWidePass(analysisID: next, days: Self.union(days, changed), airportsHold: airportsHold && !addsPositions)
    }

    static func union(_ first: [TripRecallDay], _ second: [TripRecallDay]) -> [TripRecallDay] {
        var seen = Set<String>()
        return (first + second).filter { seen.insert($0.id).inserted }.sorted { $0.interval.start < $1.interval.start }
    }

    /// What the train and airport steps of a calculation look at. `startedOn` is the analysis it started on,
    /// `analyzed` the one it worked out itself, `ridesOn` the one its train step reads; `days` the days it
    /// changed (nil: not known). Rides of `days` and of the days still pending only, and no airports, when the
    /// pass covers the analysis it started on and the change only took photos out (`keepsAirports`, after
    /// the airports held); else the whole trip's rides and its airports.
    static func scope(_ pass: TripWidePass?, wholeTrip: Bool, startedOn: UUID?, analyzed: UUID?, ridesOn: UUID?,
                      days: [TripRecallDay]?, keepsAirports: Bool) -> (rideDays: [TripRecallDay]?, collectsAirports: Bool) {
        guard !wholeTrip, let pass, let startedOn, let ridesOn, pass.analysisID == startedOn,
              ridesOn == startedOn || ridesOn == analyzed, let days else { return (nil, true) }
        return (union(pass.days, days), !(keepsAirports && pass.airportsHold))
    }
}

/// The one pass the open trip's queued route work runs once other work ends (`ArchiveStore.recalculateSoon`).
/// Photos alone keep the photos' own pass, which keeps every road but their moves. With days queued too, the
/// photos join as the days they are on and were on before a retime: one pass over those days matches every move
/// without a road there, and an edit's moves lost theirs when the stale analysis was worked out again.
enum QueuedRoutePass: Equatable {
    case photos(Set<UUID>, previousTimes: [Date])
    case days([TripRecallDay], keepsAirports: Bool)

    /// `photoTimes` holds the trip's photos and their times now; a photo no longer in the trip, or on none of
    /// `tripDays`, is on no route, so only the days of its earlier time are looked at again.
    static func merging(days: [TripRecallDay], photos: Set<UUID>, previousTimes: [Date], addsPositions: Bool,
                        photoTimes: [UUID: Date], tripDays: [TripRecallDay]) -> QueuedRoutePass? {
        let routed = photos.filter { photoTimes[$0].map { time in tripDays.contains { $0.contains(time) } } == true }
        if days.isEmpty, !routed.isEmpty { return .photos(routed, previousTimes: previousTimes) }
        let times = routed.compactMap { photoTimes[$0] } + previousTimes
        let all = TripWidePass.union(days, tripDays.filter { day in times.contains(where: day.contains) })
        return all.isEmpty ? nil : .days(all, keepsAirports: !addsPositions)
    }
}
