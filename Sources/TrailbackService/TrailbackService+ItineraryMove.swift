import Foundation
import JourneyCore

// 일정에서 옮기기 (`ArchiveStore+ItineraryMove`, `ItineraryGap`, `RecallDayTimelineView.dayGaps`): photos picked up in the
// itinerary are let go in a gap of a day. They take the gap's times (kept as estimates), join the block they were let
// go in, and the place question follows, all as one undo step "사진 옮기기".

/// 틈 (gap): one place in a day's itinerary where photos can go (`ItineraryGap`).
struct LandingGap: Equatable {
    let dayID: String
    let before: UUID?
    let beforeTime: Date?
    let after: UUID?
    let afterTime: Date?
    let landing: JournalLanding
    var blockName: String? = nil
    var follows: [UUID] = []
    var precedes: [UUID] = []
    var id: String {
        "gap|\(dayID)|\(before?.uuidString ?? "start")|\(after?.uuidString ?? "end")"
            + (follows.last.map { "|after:\($0.uuidString)" } ?? "") + (precedes.first.map { "|before:\($0.uuidString)" } ?? "")
    }
    var placesMemos: Bool { !follows.isEmpty || !precedes.isEmpty }
    func lined(follows: [UUID], precedes: [UUID] = []) -> LandingGap {
        var gap = self; gap.follows = follows; gap.precedes = precedes; return gap
    }
    /// Whether `count` photos fit here a second apart from each other and from the photos either side.
    func fits(_ count: Int) -> Bool {
        guard let beforeTime, let afterTime else { return true }
        return afterTime.timeIntervalSince(beforeTime) >= Double(count + 1) * EditSlot.leastStep
    }
    var outcome: String {
        let trimmed = blockName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed?.isEmpty == false ? trimmed : nil
        switch landing {
        case .owner: return name.map { String(localized: "\(String(describing: $0)) 묶음에 넣기") } ?? String(localized: "이 묶음에 넣기")
        case .app: return name.map { String(localized: "\(String(describing: $0)) 묶음에 넣기 · 내 묶음이 됩니다") } ?? String(localized: "묶음에 넣기 · 내 묶음이 됩니다")
        case .between:
            if before == nil, after != nil { return String(localized: "이날 처음에 놓기") }
            if after == nil, before != nil { return String(localized: "이날 끝에 놓기") }
            return before == nil ? String(localized: "이날에 놓기") : String(localized: "묶음 사이에 놓기")
        }
    }
}

/// A day's gaps while photos are moved (`RecallDayGaps`).
struct LandingGaps {
    var between: [String: LandingGap] = [:]
    var memos: [String: (follows: [UUID], precedes: [UUID])] = [:]
    var inner: [UUID: LandingGap] = [:]
    var order: [String] = []
    var all: [String: LandingGap] {
        var result: [String: LandingGap] = [:]
        for gap in between.values { result[gap.id] = gap }
        for gap in inner.values { result[gap.id] = gap }
        return result
    }
}

struct LandingContext {
    let trip: OpenTrip
    let day: TripRecallDay
    let runs: RecallDayRuns
    let cells: [JournalCell]
    /// The photos that can be moved, in capture order.
    let moving: [UUID]
    let held: Set<UUID>
    let gaps: LandingGaps
    /// Photos of another day held by an owner's block there stay in that day's record.
    var kept: [UUID] { moving.filter { runs.day.times[$0] == nil && held.contains($0) } }
}

extension TrailbackService {
    /// `ids` of the trip that can be moved, in capture order: not one the owner put in another day.
    private static func movable(_ ids: [UUID], trip: OpenTrip) -> [UUID] {
        let inTrip = Set(trip.workspace.photos.map(\.id)), times = trip.photoTimes
        var seen = Set<UUID>()
        return ids.filter { inTrip.contains($0) && trip.dayPlacements[$0] == nil && seen.insert($0).inserted }.sorted {
            (times[$0] ?? .distantFuture, $0.uuidString) < (times[$1] ?? .distantFuture, $1.uuidString)
        }
    }

    /// Which of `ids` the owner put in a block of one of the trip's day records (`ArchiveStore.blockPhotoIDs`).
    func blockHeld(_ ids: Set<UUID>, tripID: UUID) async throws -> Set<UUID> {
        let journals = try await openSession().journalSnapshot()
        var held = Set<UUID>()
        for record in journals.days where record.tripID == tripID {
            guard let cells = journals.revision(for: record.id)?.cells, cells.contains(where: { !$0.photoIDs.isEmpty && !$0.isItineraryPhotos }) else { continue }
            held.formUnion(JournalItineraryLayout(cells: cells).claimedPhotoIDs.intersection(ids))
        }
        return held
    }

    func landingContext(tripID: UUID, dayID: String, photoIDs: [UUID]) async throws -> LandingContext {
        let trip = try await loadTrip(tripID, reloading: false)
        let day = try self.day(dayID, of: trip)
        let journals = try await openSession().journalSnapshot()
        let cells = journals.days.first { $0.tripID == tripID && $0.day == day.id }.flatMap { journals.revision(for: $0.id)?.cells } ?? []
        let made = trip.events(day: day)
        let runs = RecallDayRuns.make(events: made.items, times: trip.workspace.isHistorical ? [:] : trip.runTimes(day: day), cells: cells)
        let moving = trip.workspace.isHistorical ? [] : Self.movable(photoIDs, trip: trip)
        let held = moving.isEmpty ? [] : try await blockHeld(Set(moving), tripID: tripID)
        let rules = trip.readingRules
        let rows = rules.rows(RecallDayRuns.events(made.items, runs: runs))
        let layout = JournalItineraryLayout(cells: cells, shownPhotoIDs: Set(runs.day.photoIDs))
        let placements = layout.placements(rowOf: RecallDayRuns.rowOfPhoto(rows))
        let runOfRow = RecallDayRuns.index(rows.map(\.firstPhotoID), runs: runs.runs)
        let gaps = Self.dayGaps(runs: runs, rows: rows, runOfRow: runOfRow, placements: placements, dayID: day.id, moving: moving, held: held,
                                historical: trip.workspace.isHistorical, cells: cells, placeTitle: { rules.placeTitle($0) })
        return LandingContext(trip: trip, day: day, runs: runs, cells: cells, moving: moving, held: held, gaps: gaps)
    }

    /// The day's gaps photos being moved can land in (`RecallDayTimelineView.dayGaps`): in front of each run of photos (keyed by its
    /// first photo) and at the end, and between two photos of a run, each with the photos either side, those being moved left out.
    static func dayGaps(runs: RecallDayRuns, rows: [RecallReadingRow], runOfRow: [Int: Int], placements: (before: [Int: [JournalCell]], end: [JournalCell]),
                        dayID: String, moving movingIDs: [UUID], held: Set<UUID>, historical: Bool, cells: [JournalCell],
                        placeTitle: (RecallReadingRow) -> String?) -> LandingGaps {
        var result = LandingGaps()
        for (index, row) in rows.enumerated() {
            if let first = row.firstPhotoID, let memos = placements.before[index] { result.memos[first.uuidString] = (memos.map(\.id), []) }
        }
        if !placements.end.isEmpty { result.memos["end"] = (placements.end.map(\.id), []) }
        let opening = rows.first?.firstPhotoID == nil ? rows.lazy.compactMap(\.firstPhotoID).first : nil
        if let opening, let memos = result.memos[opening.uuidString] { result.memos["start"] = ([], memos.follows) }
        let moving = Set(movingIDs)
        let times = runs.day.times
        let count = moving.filter { times[$0] != nil || !held.contains($0) }.count
        guard count > 0, !historical else { return result }
        var rowOfRun: [Int: RecallReadingRow] = [:]
        for (index, run) in runOfRow { rowOfRun[run] = rows[index] }
        let stay = runs.runs.flatMap(\.photoIDs).filter { !moving.contains($0) }
        var place: [UUID: Int] = [:]
        for (index, id) in stay.enumerated() where place[id] == nil { place[id] = index }
        var seen = Set<String>()
        func add(_ gap: LandingGap) -> LandingGap? {
            guard gap.fits(count), seen.insert(gap.id).inserted else { return nil }
            result.order.append(gap.id); return gap
        }
        func name(_ run: Int) -> String? {
            if let owner = runs.runs[run].cellID, let title = cells.first(where: { $0.id == owner })?.displayTitle, !title.isEmpty { return title }
            return rowOfRun[run].flatMap(placeTitle)
        }
        for (index, run) in runs.runs.enumerated() {
            let next = runs.runs[index...].lazy.flatMap(\.photoIDs).first { !moving.contains($0) }
            let previous = next.flatMap { place[$0] }.map { $0 > 0 ? stay[$0 - 1] : nil } ?? stay.last
            if let first = run.photoIDs.first {
                result.between[first.uuidString] = add(LandingGap(dayID: dayID, before: previous, beforeTime: previous.flatMap { times[$0] },
                    after: next, afterTime: next.flatMap { times[$0] }, landing: .between, follows: result.memos[first.uuidString]?.follows ?? []))
            }
            let landing: JournalLanding = run.cellID.map { .owner($0) } ?? .app(photoIDs: run.photoIDs.filter { !moving.contains($0) })
            for (a, b) in zip(run.photoIDs, run.photoIDs.dropFirst()) where !moving.contains(a) && !moving.contains(b) {
                result.inner[b] = add(LandingGap(dayID: dayID, before: a, beforeTime: times[a], after: b, afterTime: times[b],
                    landing: landing, blockName: name(index)))
            }
        }
        result.between["end"] = add(LandingGap(dayID: dayID, before: stay.last, beforeTime: stay.last.flatMap { times[$0] },
            after: nil, afterTime: nil, landing: .between, follows: result.memos["end"]?.follows ?? []))
        if let opening, let gap = result.between[opening.uuidString] {
            let start = gap.lined(follows: [], precedes: result.memos["start"]?.precedes ?? [])
            if start.id != gap.id, seen.insert(start.id).inserted, let at = result.order.firstIndex(of: gap.id) { result.order.insert(start.id, at: at) }
            result.between["start"] = start
        }
        return result
    }

    /// The times `count` photos take in `gap` (`ArchiveStore.landingTimes`).
    func landingTimes(_ count: Int, at gap: LandingGap, in context: LandingContext) -> [Date] {
        guard count > 0, gap.fits(count) else { return [] }
        return gapLandingTimes(count, before: gap.beforeTime, after: gap.afterTime, day: context.day)
    }

    /// "≈14:32" (or "≈14:32–14:34"; "3일차 ≈14:32" from another day) and what letting go does (`ArchiveStore.landingText`).
    private func landingText(_ ids: [UUID], at gap: LandingGap, in context: LandingContext) -> (time: String, outcome: String) {
        let day = context.day, shown = context.runs.day.times
        let kept = Set(context.kept), moving = ids.filter { !kept.contains($0) }
        let times = landingTimes(max(1, moving.count), at: gap, in: context)
        guard let first = times.first else { return ("≈", gap.outcome) }
        let fallback = context.trip.workspace.revision.trip.timeZoneID
        let zone = { (time: Date) in day.timeZoneID(at: time, fallback: fallback) }
        var time = "≈" + RecallWords.time(first, zoneID: zone(first))
        if times.count > 1, let last = times.last, RecallWords.time(last, zoneID: zone(last)) != RecallWords.time(first, zoneID: zone(first)) {
            time += "–" + RecallWords.time(last, zoneID: zone(last))
        }
        if moving.contains(where: { shown[$0] == nil }) { return (String(localized: "\(String(describing: day.number))일차 \(String(describing: time))"), String(localized: "이 자리에 놓기")) }
        return (time, gap.outcome)
    }

    func itineraryGaps(_ input: ItineraryGapsParams) async throws -> ItineraryGapsResult {
        let context = try await landingContext(tripID: input.tripID, dayID: input.day, photoIDs: input.photoIDs)
        let movingIDs = context.moving.filter { !context.kept.contains($0) }
        let all = context.gaps.all
        var infos: [String: ItineraryGapInfo] = [:]
        func info(_ gap: LandingGap, kind: String, first: UUID?, after: UUID?, place: String?) -> ItineraryGapInfo {
            let words = landingText(movingIDs, at: gap, in: context)
            return ItineraryGapInfo(id: gap.id, kind: kind, runFirstPhotoID: first, afterPhotoID: after, beforePhotoID: gap.before, place: place,
                                    startOfDay: place == "start" || context.gaps.between["start"]?.id == gap.id, outcome: words.outcome, time: words.time,
                                    blockName: gap.blockName, memosAbove: gap.follows, memosBelow: gap.precedes)
        }
        // The keys of `between` that name a photo come first, so the gap in front of a day's first row keeps its photo.
        for (key, gap) in context.gaps.between.sorted(by: { ($0.key == "start" ? 1 : 0, $0.key) < ($1.key == "start" ? 1 : 0, $1.key) }) where infos[gap.id] == nil {
            infos[gap.id] = info(gap, kind: "between", first: UUID(uuidString: key), after: nil, place: key == "start" || key == "end" ? key : nil)
        }
        for (after, gap) in context.gaps.inner where infos[gap.id] == nil {
            infos[gap.id] = info(gap, kind: "inner", first: nil, after: after, place: nil)
        }
        _ = all
        var result = ItineraryGapsResult(gaps: context.gaps.order.compactMap { infos[$0] }, kept: context.kept, moving: movingIDs)
        if !context.kept.isEmpty {
            result.notice = String(localized: "묶음에 넣은 사진 \(String(describing: context.kept.count))장은 그 날에 둡니다 · 그 날에서 묶음을 푼 뒤 옮기세요")
        }
        return result
    }

    /// The map placement of the owner's block holding `photos` in `notebook`.
    static func mapPlacement(of photos: [UUID], in notebook: JournalNotebook?) -> JournalCell.MapPlacement? {
        guard let photo = photos.first else { return nil }
        return notebook?.cells.first { JournalPhotoRuns.isRun($0) && $0.photoIDs.contains(photo) }?.mapPlacement
    }

    /// The photos of the block a landing puts photos into, as it was before the landing (`ArchiveStore.landingBlock`).
    static func landingBlock(_ landing: JournalLanding, in notebook: JournalNotebook?, day: JournalPhotoDay) -> [UUID] {
        switch landing {
        case .owner(let host):
            return notebook?.cells.first { $0.id == host }?.photoIDs ?? []
        case .app(let photoIDs):
            guard let anchor = photoIDs.first else { return [] }
            let runs = JournalPhotoRuns.runs(dayPhotoIDs: day.photoIDs, groups: day.groups, cells: notebook?.cells ?? [])
            return runs.first { $0.cellID == nil && $0.photoIDs.contains(anchor) }?.photoIDs ?? photoIDs
        case .between: return []
        }
    }

    /// Whether `moving` (in capture order) stand in `day` together and right where `gap` is (`ArchiveStore.standsAt`).
    private static func standsAt(_ moving: [UUID], gap: LandingGap, in day: JournalPhotoDay) -> Bool {
        let set = Set(moving)
        let places = day.photoIDs.enumerated().filter { set.contains($0.element) }.map(\.offset)
        guard places.count == set.count, let lo = places.first, let hi = places.last, hi - lo + 1 == places.count else { return false }
        return (lo > 0 ? day.photoIDs[lo - 1] : nil) == gap.before && (hi + 1 < day.photoIDs.count ? day.photoIDs[hi + 1] : nil) == gap.after
    }
    private static func timeStands(_ time: Date?, in gap: LandingGap) -> Bool {
        guard let time else { return true }
        return (gap.beforeTime.map { $0 <= time } ?? true) && (gap.afterTime.map { time <= $0 } ?? true)
    }

    /// Lands the photos in the gap (`ArchiveStore.landItineraryPhotos`): each takes its time there as an estimate, the day's record puts
    /// them in the block they were let go in, then the place question follows; one undo step. Let go where they stand, with the same
    /// block nothing changes; with another block only the block changes and their times stay.
    func landItineraryPhotos(_ input: ItineraryLandParams) async throws -> EditResult {
        let context = try await landingContext(tripID: input.tripID, dayID: input.day, photoIDs: input.photoIDs)
        let trip = context.trip
        guard !trip.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        let kept = Set(context.kept)
        let moving = context.moving.filter { !kept.contains($0) }
        var note: String?
        if !kept.isEmpty { note = String(localized: "묶음에 넣은 사진 \(String(describing: kept.count))장은 그 날에 둡니다 · 그 날에서 묶음을 푼 뒤 옮기세요") }
        guard let first = moving.first else { var result = EditResult(status: note, undoToken: nil); result.notice = note; return result }
        guard let gap = context.gaps.all[input.gapID] else {
            throw ServiceError(kind: "failed", message: String(localized: "그 자리를 찾을 수 없습니다. 일정이 바뀌었을 수 있어요."))
        }
        let photoDay = context.runs.day, shown = photoDay.times
        let movingSet = Set(moving)
        let holders = context.runs.runs.filter { !movingSet.isDisjoint(with: $0.photoIDs) }.map(\.cellID)
        let blocks = Set(holders)
        let fromBlock = blocks.contains { $0 != nil }
        let sameBlock: Bool = switch (blocks.count == 1 ? blocks.first : nil, gap.landing) {
        case (let holder??, .owner(let host)): holder == host
        case (.some(nil), .app), (.some(nil), .between): true
        default: false
        }
        let staying = moving.allSatisfy { shown[$0] != nil } && Self.standsAt(moving, gap: gap, in: photoDay)
            && moving.allSatisfy { Self.timeStands(shown[$0], in: gap) }
        let fromTray = moving.filter { trip.tray.contains($0) }
        let name = String(localized: "사진 옮기기")
        // Let go where they stand: only the tray is left.
        if staying && sameBlock && !gap.placesMemos {
            if fromTray.isEmpty { var result = EditResult(status: nil, undoToken: nil); result.notice = note; return result }
            var result = try await setTray(TraySetParams(tripID: input.tripID, photoIDs: fromTray, held: false))
            result.notice = note
            return result
        }
        let times = staying ? [] : landingTimes(moving.count, at: gap, in: context)
        guard staying || times.count == moving.count else {
            throw ServiceError(kind: "failed", message: String(localized: "사진이 너무 가까운 시각이라 그 사이에는 놓을 수 없습니다"))
        }
        let landed = Dictionary(uniqueKeysWithValues: zip(moving, times))
        let zone = trip.workspace.revision.trip.timeZoneID
        let settings: [UUID: ClockParameters?] = landed.mapValues { time in
            ClockParameters(timeZoneID: context.day.timeZoneID(at: time, fallback: zone), estimatedCaptureTime: time)
        }
        let oldDay = trip.photoTimes[first].flatMap { time in trip.days.first { $0.contains(time) }?.number }
        let places = TimeChangeFollowUps.placeKinds(moving, workspace: trip.workspace)
        var tokens: [UUID] = [], withdraws: [UUID] = []
        var members: [UUID] = [], after: JournalNotebook?
        var edited: JournalEditResult?
        // The day's record is opened only when its blocks change: let go inside a block, taken out of one, or beside the owner's memos.
        if moving.contains(where: { shown[$0] != nil }), gap.landing != .between || fromBlock || gap.placesMemos {
            edited = try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: nil, name: name) { notebook, _ in
                members = Self.landingBlock(gap.landing, in: notebook, day: photoDay)
                try notebook.land(moving, at: gap.landing, in: photoDay, moved: landed, following: gap.follows, preceding: gap.precedes, next: gap.after)
                after = notebook
            }
            if let token = edited?.undoToken { tokens.append(token) }
        }
        // Put into a block, a photo is taken where that block was (BlockPlace), in the same step: only the day's own photos.
        var placedByBlock: Set<UUID> = []
        var asked: [FollowUpInfo] = []
        let block = members.filter { !movingSet.contains($0) }
        let joining = moving.filter { shown[$0] != nil && !members.contains($0) }
        if edited != nil, !block.isEmpty, !joining.isEmpty {
            let placed = try await placeInBlock(joining, times: landed, into: block, placement: Self.mapPlacement(of: block, in: after),
                                                verb: "넣은", name: name, trip: trip)
            placedByBlock = placed.handled
            if let token = placed.undoToken { tokens.append(token) }
            withdraws += placed.asked.map(\.id); asked += placed.asked
        }
        var result = EditResult(status: name, undoToken: nil)
        if !settings.isEmpty {
            var written = try await writeClocks(settings, name: name, replaying: false)
            if let token = written.undoToken { tokens.append(token) }
            let start = TimeChangeStart(trip: trip, oldDay: oldDay, places: places.filter { !placedByBlock.contains($0.key) }, cameraTime: [])
            try await followTimeChange(of: moving, by: 0, start: start, plainShift: false,
                                       placeQuestion: String(localized: "위치도 인접 사진과 맞게 수정할까요?"), into: &written)
            asked += written.followUps ?? []
            result.notice = written.notice
        }
        // After the times: a time that could not be written leaves the photos in the tray.
        if !fromTray.isEmpty {
            let out = try await setTray(TraySetParams(tripID: input.tripID, photoIDs: fromTray, held: false))
            if let token = out.undoToken { tokens.append(token) }
        }
        if let note { result.notice = [result.notice, note].compactMap { $0 }.joined(separator: " · ") }
        result.followUps = asked.isEmpty ? nil : asked
        if tokens.count == 1 { result = EditResult(status: name, undoToken: tokens[0]).with(followUps: result.followUps, notice: result.notice) }
        else if tokens.count > 1 {
            let token = UUID(); undoSteps[token] = (name, .together(tokens, withdraws: withdraws))
            result = EditResult(status: name, undoToken: token).with(followUps: result.followUps, notice: result.notice)
        }
        return result
    }
}

private extension EditResult {
    func with(followUps: [FollowUpInfo]?, notice: String?) -> EditResult {
        var copy = self; copy.followUps = followUps; copy.notice = notice; return copy
    }
}
