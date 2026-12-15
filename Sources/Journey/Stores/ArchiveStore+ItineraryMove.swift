import AppKit
import JourneyCore

/// 일정에서 옮기기: photos picked up in the itinerary (from 사진 옵션, a drag, or a day's header) are moved
/// by landing them in a gap. A landing gives them the times of that gap (`EditSlot.slotTimes`, kept as
/// estimates and shown as "≈14:32"), puts them in the block they were let go in, and then asks about
/// their place, all as one undo step "사진 옮기기".
extension ArchiveStore {
    /// Picks up `ids` (in capture order) to be moved, with ↑/↓ walking `day`'s gaps. A question still
    /// asked about an earlier edit is let go. A photo the owner put in another day is left out: its time
    /// does not say where it shows. `byDrag`: picked up by a drag, so a drag let go outside a gap ends it.
    func startItineraryMove(_ ids: [UUID], on day: TripRecallDay?, byDrag: Bool = false) {
        guard let workspace = tripWorkspace, !workspace.isHistorical else { return }
        let ordered = movablePhotos(ids, in: workspace)
        guard !ordered.isEmpty else { return }
        inPlaceEdits.clear()
        itinerary.newRun.cancel()
        itinerary.moving.start(ordered, day: day?.id, held: blockPhotoIDs(among: Set(ordered), tripID: workspace.revision.trip.id), byDrag: byDrag)
    }

    /// `ids` of the trip that can be moved, in capture order: not one the owner put in another day.
    private func movablePhotos(_ ids: [UUID], in workspace: TripWorkspace) -> [UUID] {
        let inTrip = Set(workspace.photos.map(\.id)), times = itineraryPhotoTimes
        return ids.filter { inTrip.contains($0) && !isPlacedInOtherDay($0) }.sorted {
            (times[$0] ?? .distantFuture, $0.uuidString) < (times[$1] ?? .distantFuture, $1.uuidString)
        }
    }

    /// The times `count` photos take in `gap`, in order, kept inside its day: at the start or end of a
    /// day, one minute apart from the photo beside them, or spread to the day's edge when that would
    /// leave the day; on a day without photos, spread over the day. Empty when they cannot stand there
    /// a second apart from each other and from the photos either side (a burst taken in one second):
    /// they would sort past the photo after the gap.
    func landingTimes(_ count: Int, at gap: ItineraryGap) -> [Date] {
        guard count > 0, gap.fits(count) else { return [] }
        let day = tripWorkspace.flatMap { try? recallDays(for: $0) }?.first { $0.id == gap.dayID }
        var times = EditSlot.slotTimes(before: gap.beforeTime, after: gap.afterTime, count: count)
        guard let day else { return Self.keepOrder(times, in: gap) }
        if times.isEmpty { return EditSlot.slotTimes(before: day.interval.start, after: day.interval.end, count: count) }
        if gap.beforeTime == nil, let first = times.first, first < day.interval.start {
            times = EditSlot.slotTimes(before: day.interval.start, after: gap.afterTime, count: count)
        }
        if gap.afterTime == nil, let last = times.last, last >= day.interval.end {
            times = EditSlot.slotTimes(before: gap.beforeTime, after: day.interval.end.addingTimeInterval(-1), count: count)
        }
        return Self.keepOrder(times, in: gap)
    }
    /// `times`, when each stands at least `EditSlot.leastStep` after the one before it (the gap's photo
    /// before first) and before the gap's photo after; empty otherwise.
    private static func keepOrder(_ times: [Date], in gap: ItineraryGap) -> [Date] {
        let bounds = [gap.beforeTime].compactMap { $0 } + times + [gap.afterTime].compactMap { $0 }
        return zip(bounds, bounds.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= EditSlot.leastStep } ? times : []
    }

    /// Photos of another day held by a block of the owner's in their own day's record stay there: only
    /// that record can hold them. `shown`: the times of the photos `gap`'s day shows.
    private func heldElsewhere(_ ids: [UUID], shown: [UUID: Date]) -> [UUID] {
        let held = itinerary.moving.held
        return held.isEmpty ? [] : ids.filter { shown[$0] == nil && held.contains($0) }
    }

    /// The landing box's words for `ids` in `gap`: "≈14:32" (or "≈14:32–14:34" for several; "3일차 ≈14:32"
    /// when they come from another day) and what letting go does.
    func landingText(_ ids: [UUID], at gap: ItineraryGap) -> (time: String, outcome: String) {
        guard let workspace = tripWorkspace,
              let day = (try? recallDays(for: workspace))?.first(where: { $0.id == gap.dayID }) else { return ("≈", gap.outcome) }
        // Whether a photo is this day's is what the landing goes by: the photos the day shows.
        let shown = runTimes(for: day, in: workspace)
        let kept = Set(heldElsewhere(ids, shown: shown)), moving = ids.filter { !kept.contains($0) }
        let times = landingTimes(max(1, moving.count), at: gap)
        guard let first = times.first else { return ("≈", gap.outcome) }
        let zone = { (time: Date) in day.timeZoneID(at: time, fallback: workspace.revision.trip.timeZoneID) }
        var time = "≈" + RecallText.time(first, zoneID: zone(first))
        if times.count > 1, let last = times.last, RecallText.time(last, zoneID: zone(last)) != RecallText.time(first, zoneID: zone(first)) {
            time += "–" + RecallText.time(last, zoneID: zone(last))
        }
        // From another day the photos are placed by their new time alone, whatever block is around.
        if moving.contains(where: { shown[$0] == nil }) { return (String(localized: "\(String(describing: day.number))일차 \(String(describing: time))"), String(localized: "이 자리에 놓기")) }
        return (time, gap.outcome)
    }

    /// Whether `moving` (in capture order) stand in `day` (the day's photos in the itinerary's order)
    /// together and right where `gap` is: between the same photos, those being moved left out.
    static func standsAt(_ moving: [UUID], gap: ItineraryGap, in day: JournalPhotoDay) -> Bool {
        let set = Set(moving)
        let places = day.photoIDs.enumerated().filter { set.contains($0.element) }.map(\.offset)
        guard places.count == set.count, let lo = places.first, let hi = places.last, hi - lo + 1 == places.count else { return false }
        return (lo > 0 ? day.photoIDs[lo - 1] : nil) == gap.before && (hi + 1 < day.photoIDs.count ? day.photoIDs[hi + 1] : nil) == gap.after
    }

    /// Whether a photo at `time` already stands in `gap`'s time. A gap's times are those of the photos
    /// either side, but a block's gap can be narrower (`RecallItineraryBlocks.afterBound`, a move's time):
    /// a photo right after it in order and outside that time still moves into it.
    static func timeStands(_ time: Date?, in gap: ItineraryGap) -> Bool {
        guard let time else { return true }
        return (gap.beforeTime.map { $0 <= time } ?? true) && (gap.afterTime.map { time <= $0 } ?? true)
    }

    /// Lands `ids` in `gap` of `day`: each takes its time there as an estimate (the day's zone), the
    /// day's record puts them in the block they were let go in (`JournalNotebook.land`, given `photoDay`,
    /// the day's photos as the itinerary showed them), and once that is saved the row is kept in view and
    /// 위치도 인접 사진과 맞게 수정할까요? is asked. One undo step; 옮기기 상태 ends. `holders`: the blocks
    /// the photos stand in now (an owner's block's id; nil for the app's groups). Photos dragged out of
    /// the 임시 보관함 leave it in the same step.
    /// Let go where they stand: with the same block nothing changes; with another block only the block
    /// changes, and their times stay as they were. The record refusing the landing writes no time, and
    /// the photos are still being moved.
    func landItineraryPhotos(_ ids: [UUID], at gap: ItineraryGap, in day: TripRecallDay, photoDay: JournalPhotoDay?,
                             holders: [UUID?], undoManager: UndoManager?) {
        guard let workspace = tripWorkspace, !workspace.isHistorical else { return }
        let current = itineraryPhotoTimes, shown = photoDay?.times ?? [:]
        let ordered = movablePhotos(ids, in: workspace)
        let kept = heldElsewhere(ordered, shown: shown)
        let moving = ordered.filter { !kept.contains($0) }
        let wasMoving = itinerary.moving.photoIDs, held = itinerary.moving.held
        itinerary.moving.end()
        if !kept.isEmpty { status = String(localized: "묶음에 넣은 사진 \(String(describing: kept.count))장은 그 날에 둡니다 · 그 날에서 묶음을 푼 뒤 옮기세요") }
        guard let first = moving.first else { return }
        let blocks = Set(holders)
        let fromBlock = blocks.contains { $0 != nil }
        let sameBlock: Bool = switch (blocks.count == 1 ? blocks.first : nil, gap.landing) {
        case (let holder??, .owner(let host)): holder == host
        case (.some(nil), .app), (.some(nil), .between): true
        default: false
        }
        let staying = photoDay.map { moving.allSatisfy { shown[$0] != nil } && Self.standsAt(moving, gap: gap, in: $0) } ?? false
            && moving.allSatisfy { Self.timeStands(shown[$0], in: gap) }
        // Photos of the 임시 보관함 leave it with the landing, in the same step; let go where they stand,
        // they only leave it (그대로 되돌리기).
        let fromTray = trayPhotos(among: moving)
        // Let go beside the owner's memos (`ItineraryGap.follows`, `precedes`), the record puts them
        // after those above the line and before those under it.
        if staying && sameBlock && !gap.placesMemos {
            if !fromTray.isEmpty { takeOutOfTray(fromTray, undoManager: undoManager) }
            return
        }
        let times = staying ? [] : landingTimes(moving.count, at: gap)
        guard staying || times.count == moving.count else {
            itinerary.moving.start(wasMoving.isEmpty ? moving : wasMoving, day: day.id, held: held, byDrag: false)
            status = String(localized: "사진이 너무 가까운 시각이라 그 사이에는 놓을 수 없습니다")
            return
        }
        let landed = Dictionary(uniqueKeysWithValues: zip(moving, times))
        let zone = workspace.revision.trip.timeZoneID
        let settings: [UUID: ClockParameters?] = landed.mapValues { time in
            ClockParameters(timeZoneID: day.timeZoneID(at: time, fallback: zone), estimatedCaptureTime: time)
        }
        let edit = inPlaceEdits.begin(photo: first)
        let oldDay = current[first].flatMap { tripDay(containing: $0)?.number }
        let places = placeKinds(moving)
        // `name` is kept Korean for the edit records; `shownName` is what ⌘Z says.
        let name = "사진 옮기기", shownName = String(localized: "사진 옮기기")
        let undo = undoManager ?? NSApp.keyWindow?.undoManager
        let write: @MainActor (JournalEditorDraft?) -> Void = { [weak self] draft in
            guard let self else { return }
            // The record first: refused, it writes no time, and the photos are still being moved. One
            // event, so the record's edit and the times are one undo step.
            var placedByBlock: Set<UUID> = []
            if let draft, let photoDay {
                // The block they are let go in, as it was: its photos say where it stands. A photo that
                // was in it already (moved inside its own block) is not put into it.
                let members = Self.landingBlock(gap.landing, in: draft.notebook, day: photoDay)
                let movingSet = Set(moving), block = members.filter { !movingSet.contains($0) }
                do {
                    try draft.editNotebook(undoManager: undo, name: shownName) { try $0.land(moving, at: gap.landing, in: photoDay, moved: landed, following: gap.follows, preceding: gap.precedes, next: gap.after) }
                    self.journalError = ""
                } catch {
                    self.journalError = error.localizedDescription
                    self.itinerary.moving.start(moving, day: day.id, held: held, byDrag: false)
                    return
                }
                // Put into a block, a photo is taken where that block was, as 묶음 합치기 says (BlockPlace),
                // in the same step: only the day's own photos, whose block this record holds.
                let joining = moving.filter { shown[$0] != nil && !members.contains($0) }
                if !block.isEmpty, !joining.isEmpty {
                    placedByBlock = self.placeInBlock(joining, times: landed, into: block, placement: Self.mapPlacement(of: block, in: draft.notebook),
                        verb: "넣은", name: name, undoManager: undo)
                }
            }
            // A photo the block placed, or offered its place, is not asked about its neighbours' places too.
            let asked = places.filter { !placedByBlock.contains($0.key) }
            let timed = self.setCaptureTimes(settings, name: name, undoManager: undo) { [weak self] in
                guard let self, self.inPlaceEdits.isCurrent(edit) else { return }
                self.followTimeChange(of: moving, by: 0, oldDay: oldDay, plainShift: false, places: asked,
                    placeQuestion: String(localized: "위치도 인접 사진과 맞게 수정할까요?"))
            }
            // After the times: a time that could not be written leaves the photos in the tray.
            if !fromTray.isEmpty { self.setTrayHeld(fromTray, held: false, name: name, undoManager: undo, unless: timed) }
            undo?.setActionName(shownName)
        }
        // The day's record is opened only when its blocks change: let go inside a block, taken out of
        // one, or let go beside the owner's memos, which then stand on the right side of them. Photos from another day
        // are not this day's record's: their new time alone places them.
        if photoDay != nil, moving.contains(where: { shown[$0] != nil }), gap.landing != .between || fromBlock || gap.placesMemos {
            startInlineJournal(day, insert: nil, before: nil, undoManager: undo) { draft in write(draft) }
        } else {
            write(nil)
        }
    }

    /// The photos of the block a landing puts photos into, as it was before the landing (photos being
    /// moved that were in it included): the owner's block it names, or the app's group it was let go
    /// inside; none between blocks.
    static func landingBlock(_ landing: JournalLanding, in notebook: JournalNotebook?, day: JournalPhotoDay) -> [UUID] {
        switch landing {
        case .owner(let host):
            return notebook?.cells.first { $0.id == host }?.photoIDs ?? []
        case .app(let photoIDs):
            // The landing names the group by its photos that stay; the group as it stood holds the moved ones too.
            guard let anchor = photoIDs.first else { return [] }
            let runs = JournalPhotoRuns.runs(dayPhotoIDs: day.photoIDs, groups: day.groups, cells: notebook?.cells ?? [])
            return runs.first { $0.cellID == nil && $0.photoIDs.contains(anchor) }?.photoIDs ?? photoIDs
        case .between: return []
        }
    }
}
