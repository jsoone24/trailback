import AppKit
import JourneyCore

/// 이어서 묻기: one question the app asks right after an edit, where the edit happened, such as
/// "위치도 바뀐 시간에 맞춰 앞뒤 사진 사이로 옮길까요? [맞추기] [그대로]". Never an alert or a window.
/// The first button is the recommended one and takes Return; Esc and the next unrelated edit answer
/// with the other (`decline`), which changes nothing.
struct EditFollowUp: Identifiable {
    /// Where the row stands: under the itinerary row of a photo, under the itinerary block holding a
    /// photo (a block edit's question about where its photos stand), in the map's edit row, or in 사진 정보.
    enum Site: Hashable { case photo(UUID), block(UUID), map, inspector(UUID) }
    let id = UUID()
    let site: Site
    let question: String
    /// The button that makes the change.
    let acceptTitle: String
    /// The button that leaves things as they are.
    let declineTitle: String
    /// Whether `acceptTitle` is the first button: yes when what it replaces is itself an estimate, no
    /// when the photo's own GPS fix or EXIF time would be replaced, since a recorded value is evidence.
    let recommendsAccept: Bool
    /// The capture time of the photo the question stands under, for a question the app asks on its own (not
    /// right after an edit of the owner's on the day shown): it waits until that photo's day is the one
    /// shown, so it is never asked where nobody can see it, and no other day's change lets it go.
    var boundTo: Date? = nil
    /// Makes the change: one undo step of its own, so ⌘Z takes it back before the edit it follows.
    let accept: @MainActor (UndoManager?) -> Void

    /// The same question after `notice` ("3일차로 옮겨졌습니다"), which the status line, quiet while a
    /// question shows, would otherwise hide.
    func noting(_ notice: String) -> EditFollowUp {
        EditFollowUp(site: site, question: notice + ". " + question, acceptTitle: acceptTitle, declineTitle: declineTitle,
            recommendsAccept: recommendsAccept, boundTo: boundTo, accept: accept)
    }
}

/// Whether an in-place write failed: its undo step, registered before the write ran, then changes
/// nothing (and neither does the redo of that), so ⌘Z never writes over a change that did not happen.
@MainActor final class EditWriteOutcome { var failed = false }

/// The in-place edits of the open trip: the 이어서 묻기 being asked, the ones waiting, and the writes
/// on their way to the library. Edits are saved one after another in the order they were made.
@MainActor @Observable final class InPlaceEditState {
    /// The one question showing. While it shows, the status line shows nothing else.
    private(set) var followUp: EditFollowUp?
    /// A photo whose time 시간 바꾸기 (menu or ⇧⌘K) asked to type over: its itinerary line opens its
    /// field and clears this.
    var timeEditRequest: UUID?
    @ObservationIgnored private var waiting: [EditFollowUp] = []
    /// Questions bound to a day (`EditFollowUp.boundTo`) whose day is not the one shown: the status line stays
    /// as it is meanwhile, and each is asked when its day is chosen.
    @ObservationIgnored private var held: [EditFollowUp] = []
    /// The day shown (nil before the trip's first day is chosen).
    @ObservationIgnored private var shownDay: DateInterval?
    /// Writes still on their way, chained so each starts after the one before has been read back.
    @ObservationIgnored fileprivate var writes: Task<Void, Never>?
    @ObservationIgnored fileprivate var pendingWrites = 0
    /// What the latest writes set, until they are read back: an undo registered meanwhile restores
    /// these, not what the last snapshot still says.
    @ObservationIgnored fileprivate var writtenClocks: [UUID: ClockParameters?] = [:]
    @ObservationIgnored fileprivate var writtenPlaces: [UUID: PhotoPlaceSetting] = [:]
    /// Capture times written and not yet read back into the open trip: the itinerary stands the photos
    /// at them at once, so a photo let go beside a memo shows there while the write waits behind route
    /// work. Each goes when the trip read shows that time (`confirmTimes`), or when its write failed.
    private(set) var shownTimes: [UUID: Date?] = [:]
    /// The write that set each of `shownTimes`.
    @ObservationIgnored private var shownBy: [UUID: ObjectIdentifier] = [:]
    fileprivate func show(_ time: Date?, of id: UUID, by outcome: EditWriteOutcome) {
        shownTimes[id] = .some(time); shownBy[id] = ObjectIdentifier(outcome)
    }
    /// Lets go of the times the trip read `workspace` now shows (all of them for no trip, or another
    /// trip's past record), and of photos no longer in it.
    func confirmTimes(in workspace: TripWorkspace?) {
        guard !shownTimes.isEmpty else { return }
        guard let workspace, !workspace.isHistorical else { shownTimes = [:]; shownBy = [:]; return }
        let read = Dictionary(workspace.photos.map { ($0.id, $0.time) }, uniquingKeysWith: { first, _ in first })
        for (id, time) in shownTimes {
            let stands: Bool = switch (read[id], time) {
            case (nil, _): true
            case (.some(nil), nil): true
            case (.some(let now?), let shown?): abs(now.timeIntervalSince(shown)) < 0.001
            default: false
            }
            if stands { shownTimes[id] = nil; shownBy[id] = nil }
        }
    }
    /// A write that failed: the times it set show no more.
    fileprivate func forget(_ outcome: EditWriteOutcome) {
        let key = ObjectIdentifier(outcome)
        for (id, by) in shownBy where by == key { shownTimes[id] = nil; shownBy[id] = nil }
    }
    /// The trip's photos with the times written and not yet read back.
    func shown(_ photos: [TripPhotoMoment]) -> [TripPhotoMoment] {
        guard !shownTimes.isEmpty else { return photos }
        return photos.map { moment in
            guard let time = shownTimes[moment.id], time != moment.time else { return moment }
            return TripPhotoMoment(photoID: moment.photoID, time: time, coordinate: moment.coordinate, locationBasis: moment.locationBasis,
                                   clockRevisionID: moment.clockRevisionID, locationRevisionID: moment.locationRevisionID, manualAnchor: moment.manualAnchor)
        }
    }
    /// Photos edited since the last recalculation, the times they had, and the wait before it starts.
    @ObservationIgnored fileprivate var retimed: Set<UUID> = []
    @ObservationIgnored fileprivate var replaced: Set<UUID> = []
    @ObservationIgnored fileprivate var previousTimes: [Date] = []
    @ObservationIgnored fileprivate var recalculation: Task<Void, Never>?
    /// Whether an edit is still being written or waits out the pause before its pass is queued: the open
    /// trip's analysis changes once more after it.
    var queuesPass: Bool { pendingWrites > 0 || !retimed.isEmpty || !replaced.isEmpty }

    /// Asks `followUp` now, or after the questions already asked or waiting.
    func offer(_ followUp: EditFollowUp) {
        if let time = followUp.boundTo, !(shownDay.map { $0.start <= time && time < $0.end } ?? false) { held.append(followUp) }
        else if self.followUp == nil { self.followUp = followUp } else { waiting.append(followUp) }
    }
    /// Answers the showing question (`accept` makes its change) and shows the next one waiting.
    func answer(accept: Bool, undoManager: UndoManager?) {
        guard let current = followUp else { return }
        followUp = waiting.isEmpty ? nil : waiting.removeFirst()
        if accept { current.accept(undoManager) }
    }
    /// Answers every question asked or waiting with its decline: the owner went on to something else. A
    /// question held for a day not shown yet was not seen, so it stays.
    func clear() { followUp = nil; waiting = [] }
    /// Takes back one question, asked or waiting, without answering it: the edit it is about was undone.
    func withdraw(_ id: UUID) {
        waiting.removeAll { $0.id == id }; held.removeAll { $0.id == id }
        if followUp?.id == id { followUp = waiting.isEmpty ? nil : waiting.removeFirst() }
    }
    /// Counts the owner's edits, so the questions of an edit still being saved are not asked once the
    /// owner has gone on to another edit or another photo.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var editedPhoto: UUID?
    /// A new edit of `photo` starts: earlier questions, asked or coming, are let go.
    func begin(photo: UUID?) -> Int { clear(); generation += 1; editedPhoto = photo; return generation }
    /// Whether the edit `begin` numbered is still the owner's latest.
    func isCurrent(_ edit: Int) -> Bool { edit == generation }
    /// Another photo was chosen: a question about the one before is answered with its decline.
    func selectionChanged(to id: UUID?) {
        if let editedPhoto, id != editedPhoto { generation += 1; self.editedPhoto = nil }
        switch followUp?.site {
        case .photo(let photo)?, .inspector(let photo)?: if photo != id { clear() }
        case .block?, .map?, nil: break
        }
    }
    /// Another day (`day`) was chosen: a question an edit asked under a block shows only under that day's
    /// row, so it is answered with its decline, and the status line speaks again. A question bound to a
    /// day waits for it (`held`) and is asked when it is chosen.
    func dayChanged(to day: DateInterval) {
        shownDay = day
        let asked = (followUp.map { [$0] } ?? []) + waiting + held
        followUp = nil; waiting = []; held = []
        for question in asked {
            if case .block = question.site, question.boundTo == nil { continue }
            offer(question)
        }
    }
    /// Another trip was chosen: nothing asked or held belongs to it.
    func tripChanged() { followUp = nil; waiting = []; held = []; shownDay = nil }
    /// The showing question when it stands at `site`.
    func followUp(at site: EditFollowUp.Site) -> EditFollowUp? { followUp?.site == site ? followUp : nil }
    /// Puts `notice` before the showing question; false when none shows.
    func note(_ notice: String) -> Bool {
        guard let followUp else { return false }
        self.followUp = followUp.noting(notice); return true
    }
}

/// A write that registers no undo of its own: a new edit, or the undo or redo of a step its caller keeps.
enum UnregisteredWrite { case edit, replay }

extension ArchiveStore {
    /// How long after the last edit the touched days are recalculated: edits in a row run it once.
    static let editRecalculationDelay = Duration.milliseconds(800)

    // MARK: Undoable writes

    /// Sets the capture time of each photo at once (nil goes back to the camera's time) as one undo step
    /// named `name` ("시간 바꾸기"), and recalculates the touched days once the owner pauses. Written
    /// outside `perform`, so a 동선 계산 in progress never refuses it. `then` runs once the change has
    /// been read back (not when ⌘Z or ⇧⌘Z replays it), for a follow-up question. A time the owner typed
    /// goes into `reportedCaptureTime`, one the app worked out into `estimatedCaptureTime`.
    /// `unregistered` writes with no undo of its own, for a step whose undo is kept by its caller: as a
    /// new edit, or as that step's undo or redo (`.replay`).
    /// Returns the write's outcome, for a write that depends on it.
    @discardableResult
    func setCaptureTimes(_ settings: [UUID: ClockParameters?], name: String, undoManager: UndoManager?,
                         unless skipped: EditWriteOutcome? = nil, unregistered: UnregisteredWrite? = nil,
                         then: (@MainActor () -> Void)? = nil) -> EditWriteOutcome? {
        guard let session, !settings.isEmpty else { return nil }
        let edits = inPlaceEdits
        let undo = unregistered == nil ? undoManager ?? NSApp.keyWindow?.undoManager : nil
        let replaying = unregistered.map { $0 == .replay } ?? undo.map { $0.isUndoing || $0.isRedoing } ?? false
        // A replay is an edit of its own: the questions of the write it takes back are not asked.
        if replaying { _ = edits.begin(photo: nil) }
        let previous = Dictionary(uniqueKeysWithValues: settings.keys.map { id in
            (id, edits.writtenClocks[id] ?? snapshot?.temporal.clockParameters(for: id))
        })
        let outcome = EditWriteOutcome()
        // Registered now, so that while an undo runs this registration becomes its redo. It acts only
        // on the library it was made in.
        if let undo {
            undo.registerUndo(withTarget: self) { store in
                guard store.session === session else { return }
                store.setCaptureTimes(previous, name: name, undoManager: undo, unless: outcome)
            }
            undo.setActionName(String(localized: String.LocalizationValue(name)))
        }
        let ids = Set(settings.keys), before = tripPhotoTimes(ids)
        for (id, value) in settings {
            edits.writtenClocks[id] = value
            // Shown at once in the itinerary; a setting the library would refuse shows nothing new.
            if let record = photo(id), let resolved = try? CameraClock.resolve(record.metadata, parameters: value) {
                edits.show(resolved.corrected, of: id, by: outcome)
            }
        }
        enqueueEdit(failure: "시간을 바꾸지 못했습니다", outcome: outcome, unless: skipped) { [weak self] in
            _ = try await session.correctClocks(settings, reason: Self.editReason(name))
            // A time put back by ⌘Z or ⇧⌘Z is a new clock record: a reviewed estimate made for that time
            // holds again, rather than leaving the photo at its GPS or nowhere.
            if replaying { try await session.reviveReviewedEstimates(ids, reason: Self.editReason(name)) }
            guard let self else { return }
            try await self.refreshAfterPhotoCorrection()
            // A camera the owner has set a time for is no longer doubted.
            self.refreshPhotoDoubts()
            self.scheduleEditRecalculation(retimed: ids, replaced: [], previousTimes: before)
            if !replaying { then?() }
        }
        return outcome
    }

    /// Sets the place of each photo at once as one undo step named `name` ("위치 옮기기"), and
    /// recalculates the touched days once the owner pauses. `.recorded` goes back to the photo's own GPS
    /// or the app's estimate; an estimated anchor (`ManualPhotoAnchor(estimated: true)`) reads as an
    /// estimate. Written outside `perform`, like `setCaptureTimes`, and `then` runs the same way.
    @discardableResult
    func setPhotoPlaces(_ places: [UUID: PhotoPlaceSetting], name: String, undoManager: UndoManager?,
                        unless skipped: EditWriteOutcome? = nil, then: (@MainActor () -> Void)? = nil) -> EditWriteOutcome? {
        guard let session, !places.isEmpty else { return nil }
        let edits = inPlaceEdits
        let undo = undoManager ?? NSApp.keyWindow?.undoManager
        let replaying = undo.map { $0.isUndoing || $0.isRedoing } ?? false
        if replaying { _ = edits.begin(photo: nil) }
        let previous = Dictionary(uniqueKeysWithValues: places.keys.map { id in
            (id, edits.writtenPlaces[id] ?? snapshot?.temporal.placeSetting(for: id) ?? .recorded)
        })
        let outcome = EditWriteOutcome()
        if let undo {
            undo.registerUndo(withTarget: self) { store in
                guard store.session === session else { return }
                store.setPhotoPlaces(previous, name: name, undoManager: undo, unless: outcome)
            }
            undo.setActionName(String(localized: String.LocalizationValue(name)))
        }
        for (id, value) in places { edits.writtenPlaces[id] = value }
        let ids = Set(places.keys)
        enqueueEdit(failure: "위치를 바꾸지 못했습니다", outcome: outcome, unless: skipped) { [weak self] in
            try await session.setPhotoPlaces(places, reason: Self.editReason(name))
            guard let self else { return }
            try await self.refreshAfterPhotoCorrection()
            self.reloadPhotoPlacements()
            self.scheduleEditRecalculation(retimed: [], replaced: ids, previousTimes: [])
            if !replaying { then?() }
        }
        return outcome
    }

    /// A photo's place as the latest in-place edits set it, before the library has read them back.
    func pendingPlaceSetting(for id: UUID) -> PhotoPlaceSetting? {
        inPlaceEdits.writtenPlaces[id] ?? snapshot?.temporal.placeSetting(for: id)
    }

    /// The reason kept with an in-place edit's record: the action's name, as 이전 고친 기록 lists it.
    private static func editReason(_ name: String) -> String { String(localized: "\(String(describing: name)) · 일정·지도에서 바로 고침") }

    /// Runs `work` after the writes before it. When the write `skipped` stands for failed, this one is its
    /// undo or redo and changes nothing; a failure of this one is kept in `outcome` the same way.
    func enqueueEdit(failure: String, outcome: EditWriteOutcome, unless skipped: EditWriteOutcome?,
                             _ work: @escaping @MainActor () async throws -> Void) {
        let edits = inPlaceEdits, before = edits.writes
        edits.pendingWrites += 1
        edits.writes = Task { @MainActor [weak self] in
            await before?.value
            if skipped?.failed == true { outcome.failed = true }
            else {
                do { try await work() } catch { outcome.failed = true; self?.reportOnStatusLine(failure, error) }
            }
            if outcome.failed { edits.forget(outcome) }
            edits.pendingWrites -= 1
            if edits.pendingWrites == 0 { edits.writtenClocks = [:]; edits.writtenPlaces = [:] }
        }
    }

    /// Returns once the in-place edits made until now are written: a route pass started under one goes stale.
    func inPlaceEditsWritten() async {
        while inPlaceEdits.pendingWrites > 0, let writes = inPlaceEdits.writes { await writes.value }
    }

    /// One recalculation of the touched days, `editRecalculationDelay` after the last edit; it waits
    /// for a 동선 계산 already running (`recalculateDays` does).
    func scheduleEditRecalculation(retimed: Set<UUID>, replaced: Set<UUID>, previousTimes: [Date]) {
        let edits = inPlaceEdits
        edits.retimed.formUnion(retimed); edits.replaced.formUnion(replaced); edits.previousTimes += previousTimes
        edits.recalculation?.cancel()
        edits.recalculation = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.editRecalculationDelay)
            guard !Task.isCancelled, let self else { return }
            let retimed = edits.retimed, replaced = edits.replaced, times = edits.previousTimes
            edits.retimed = []; edits.replaced = []; edits.previousTimes = []
            if retimed.isEmpty { self.recalculateRoutes(of: replaced) }
            else { self.recalculateDays(of: retimed.union(replaced), previousTimes: times) }
        }
    }

    // MARK: Where and when, in the open trip

    /// The day's timed positions (`EditSlot`): track readings and the located photos at their times,
    /// leaving out `excluding` (the photos being moved).
    func editSlotPoints(on day: TripRecallDay, excluding: Set<UUID>) -> (route: [EditSlot.Point], photos: [EditSlot.Point]) {
        guard let workspace = tripWorkspace else { return ([], []) }
        let span = DateInterval(start: day.interval.start.addingTimeInterval(-3 * 3600), end: day.interval.end.addingTimeInterval(3 * 3600))
        let away = mapAwayPhotoIDs.union(photoPlacementChoices.filter { $0.value == .hidden }.keys)
        let photos = workspace.photos.compactMap { moment -> EditSlot.Point? in
            guard !excluding.contains(moment.id), !away.contains(moment.id), let time = moment.time, span.contains(time),
                  let coordinate = shownCoordinate(of: moment) ?? photoEstimates[moment.id] else { return nil }
            return EditSlot.Point(time: time, coordinate: coordinate)
        }
        let track = workspace.observations.lazy.filter { $0.origin.isTrackEvidence && span.contains($0.timestamp) }
            .map { EditSlot.Point(time: $0.timestamp, coordinate: $0.coordinate) }
        return (Array(track) + photos, photos)
    }
    /// Where the traveller was at `time` on the open trip, without the photos being moved.
    func slotCoordinate(at time: Date, excluding: Set<UUID>) -> GeoCoordinate? {
        guard let day = tripDay(containing: time) else { return nil }
        let points = editSlotPoints(on: day, excluding: excluding)
        return EditSlot.slotCoordinate(at: time, route: points.route, photos: points.photos)
    }
    /// When the open trip's route passed nearest `point` on the day of `around`, without the photos being moved.
    func routeTime(near point: GeoCoordinate, around: Date, excluding: Set<UUID>) -> Date? {
        guard let day = tripDay(containing: around) else { return nil }
        return EditSlot.routeTime(near: point, route: editSlotPoints(on: day, excluding: excluding).route)
    }
    func tripDay(containing time: Date) -> TripRecallDay? {
        guard let workspace = tripWorkspace else { return nil }
        return (try? recallDays(for: workspace))?.first { $0.contains(time) }
    }

    // MARK: 시간 바꾸기 in the itinerary

    /// The owner typed `time` for one photo: it becomes the photo's own reported time ("시간 바꾸기"),
    /// read in `zoneID`. The photo then stays in view, and the follow-ups are asked: its place, and the
    /// other photos of the same camera.
    /// A photo without a time is given `time` the same way, with no question about its camera.
    func changeCaptureTime(of photoID: UUID, to time: Date, zoneID: String, undoManager: UndoManager?) {
        guard let moment = tripWorkspace?.photos.first(where: { $0.id == photoID }), moment.time != time else { return }
        let edit = inPlaceEdits.begin(photo: photoID)
        let old = moment.time, oldDay = old.flatMap { tripDay(containing: $0)?.number }, plainShift = old != nil && isCameraTime(photoID)
        let places = placeKinds([photoID])
        setCaptureTimes([photoID: ClockParameters(timeZoneID: zoneID, reportedCaptureTime: time)], name: String(localized: "시간 바꾸기"), undoManager: undoManager) { [weak self] in
            guard let self, self.inPlaceEdits.isCurrent(edit) else { return }
            self.followTimeChange(of: [photoID], by: old.map { time.timeIntervalSince($0) } ?? 0, oldDay: oldDay, plainShift: plainShift, places: places)
        }
    }

    /// The owner typed a new start for a group: every photo of it moves by the same amount, each keeping
    /// what kind of time it has (`ClockParameters.shifted`), as one undo step.
    func shiftCaptureTimes(of photoIDs: [UUID], from start: Date, to time: Date, undoManager: UndoManager?) {
        let delta = time.timeIntervalSince(start)
        guard delta != 0, let first = photoIDs.first else { return }
        let edit = inPlaceEdits.begin(photo: first)
        let oldDay = tripDay(containing: start)?.number
        let settings = Dictionary(uniqueKeysWithValues: photoIDs.map { id in
            (id, Optional(ClockParameters.shifted(inPlaceEdits.writtenClocks[id] ?? snapshot?.temporal.clockParameters(for: id), by: delta)))
        })
        let plainShift = photoIDs.allSatisfy(isCameraTime), places = placeKinds(photoIDs)
        setCaptureTimes(settings, name: String(localized: "시간 바꾸기"), undoManager: undoManager) { [weak self] in
            guard let self, self.inPlaceEdits.isCurrent(edit) else { return }
            self.followTimeChange(of: photoIDs, by: delta, oldDay: oldDay, plainShift: plainShift, places: places)
        }
    }

    /// The photo's time before this edit came from its camera clock, not typed or estimated.
    func isCameraTime(_ id: UUID) -> Bool {
        let basis = photoCaptureDisplayIndex.value(for: id)?.basis
        return basis == .embedded || basis == .clockCorrected
    }

    /// What a photo's place was before a time edit: an estimate (the app's, or one the owner accepted),
    /// evidence (its own GPS, or a place the owner picked), or neither. Read before the write, since a
    /// reviewed estimate no longer holds once the time changed.
    enum PlaceKind {
        case estimated, recorded, none
        init(_ basis: TripPhotoMoment.LocationBasis) {
            switch basis {
            case .reviewedEstimate: self = .estimated
            case .embedded, .humanAnchor: self = .recorded
            case .unknown: self = .none
            }
        }
    }
    func placeKinds(_ ids: [UUID]) -> [UUID: PlaceKind] {
        let wanted = Set(ids)
        return Dictionary(uniqueKeysWithValues: (tripWorkspace?.photos ?? []).filter { wanted.contains($0.id) }.map { ($0.id, PlaceKind($0.locationBasis)) })
    }

    /// After a time change: keep the photo in view (on its new day), then ask about its place and
    /// about the same camera's other photos. A move to another day is said before the question.
    func followTimeChange(of ids: [UUID], by delta: TimeInterval, oldDay: Int?, plainShift: Bool, places: [UUID: PlaceKind],
                          placeQuestion: String = String(localized: "위치도 바뀐 시간에 맞춰 앞뒤 사진 사이로 옮길까요?")) {
        guard let workspace = tripWorkspace, let first = ids.first else { return }
        let moved = Set(ids)
        let moments = workspace.photos.filter { moved.contains($0.id) }
        showPhotoInItinerary(first)
        offerPlaceFollowUp(for: moments, places: places, question: placeQuestion)
        if plainShift { offerCameraFollowUp(for: moved, site: first, by: delta) }
        if oldDay != nil, let time = moments.first(where: { $0.id == first })?.time, let day = tripDay(containing: time), day.number != oldDay {
            let notice = String(localized: "\(String(describing: day.number))일차로 옮겨졌습니다")
            if !inPlaceEdits.note(notice) { status = notice }
        }
    }

    /// 위치도 바뀐 시간에 맞춰 앞뒤 사진 사이로 옮길까요? — for photos whose place was an estimate (a photo
    /// without its own place follows its new time by itself), or whose own GPS or the owner's place lies
    /// more than a kilometre from where the traveller was at the new time. 맞추기 is the first answer
    /// only when every place it would replace is an estimate: evidence, and the owner's own choice, stay
    /// unless the owner says otherwise.
    private func offerPlaceFollowUp(for moments: [TripPhotoMoment], places: [UUID: PlaceKind], question: String) {
        let moved = Set(moments.map(\.id))
        var targets: [UUID: GeoCoordinate] = [:], recorded = false
        // Each touched day's timed positions are gathered once, for all the photos moved onto it.
        let days = tripWorkspace.flatMap { try? recallDays(for: $0) } ?? []
        var points: [Int: (route: [EditSlot.Point], photos: [EditSlot.Point])] = [:]
        for moment in moments {
            guard let time = moment.time, let day = days.first(where: { $0.contains(time) }) else { continue }
            let dayPoints = points[day.number] ?? editSlotPoints(on: day, excluding: moved)
            points[day.number] = dayPoints
            guard let slot = EditSlot.slotCoordinate(at: time, route: dayPoints.route, photos: dayPoints.photos) else { continue }
            let kind = places[moment.id] ?? .none
            let far = shownCoordinate(of: moment).map { GeoMath.distance($0, slot) > 1_000 } ?? false
            guard kind == .estimated || (far && kind == .recorded) else { continue }
            if kind == .recorded { recorded = true }
            targets[moment.id] = slot
        }
        guard let site = moments.first(where: { targets[$0.id] != nil })?.id else { return }
        let places = targets.compactMapValues { coordinate in
            (try? ManualPhotoAnchor(placeName: "", coordinate: coordinate, radiusMeters: nil, reason: String(localized: "바뀐 시간에 맞춰 앞뒤 사진 사이로 짐작한 위치"),
                originalSHA256: nil, estimated: true)).map { PhotoPlaceSetting(anchor: $0) }
        }
        guard !places.isEmpty else { return }
        let asked = places.count > 1 ? String(localized: "사진 \(String(describing: places.count))장의 \(String(describing: question))") : question
        inPlaceEdits.offer(EditFollowUp(site: .photo(site), question: asked,
            acceptTitle: String(localized: "맞추기"), declineTitle: String(localized: "그대로"), recommendsAccept: !recorded) { [weak self] undo in
            self?.setPhotoPlaces(places, name: "위치 맞추기", undoManager: undo)
        })
    }

    /// 같은 카메라 사진 100장도 2시간 늦출까요? — the trip's other photos from the same camera and folder
    /// whose time is still the camera's, moved by the same amount.
    private func offerCameraFollowUp(for moved: Set<UUID>, site: UUID, by delta: TimeInterval) {
        guard let workspace = tripWorkspace, let record = photo(site), let camera = record.metadata.camera, !camera.isEmpty else { return }
        let others = workspace.photos.compactMap { moment -> UUID? in
            guard !moved.contains(moment.id), moment.time != nil, isCameraTime(moment.id), let other = photo(moment.id),
                  other.sourceID == record.sourceID, other.metadata.camera == camera else { return nil }
            return moment.id
        }
        guard !others.isEmpty else { return }
        let clocks = snapshot?.temporal
        let settings = Dictionary(uniqueKeysWithValues: others.map { id in
            (id, Optional(ClockParameters.shifted(clocks?.clockParameters(for: id), by: delta)))
        })
        inPlaceEdits.offer(EditFollowUp(site: .photo(site), question: String(localized: "같은 카메라 사진 \(String(describing: TripStatistics.grouped(others.count)))장도 \(String(describing: RecallShiftText.text(delta)))?"),
            acceptTitle: String(localized: "모두 옮기기"), declineTitle: moved.count > 1 ? String(localized: "이 묶음만") : String(localized: "이 사진만"), recommendsAccept: true) { [weak self] undo in
            self?.setCaptureTimes(settings, name: "같은 카메라 시간 바꾸기", undoManager: undo)
        })
    }
}

extension ArchiveStore {
    /// 카메라 시계의 시간대 in 사진 정보: the photo's camera clock read in `zoneID` (nil: the offset the
    /// photo recorded), at once and undoable ("시간대 바꾸기"). Then the same camera's other photos are
    /// offered the same zone.
    func changeClockZone(of photoID: UUID, to zoneID: String?, repeated: ClockParameters.RepeatedTime? = nil, undoManager: UndoManager?) {
        guard let record = photo(photoID) else { return }
        let current = inPlaceEdits.writtenClocks[photoID] ?? snapshot?.temporal.clockParameters(for: photoID)
        guard current?.timeZoneID != zoneID || (repeated != nil && repeated != current?.repeatedTime) else { return }
        let zoned = ClockParameters.zoned(current, zoneID)
        let next = repeated.map { ClockParameters(timeZoneID: zoned.timeZoneID, repeatedTime: $0, offsetSeconds: zoned.offsetSeconds,
            driftPPM: zoned.driftPPM, anchor: zoned.anchor) } ?? zoned
        // A wall time the zone skips (or no zone for a photo that recorded none) cannot be read.
        guard (try? CameraClock.resolve(record.metadata, parameters: next))?.corrected != nil else {
            status = String(localized: "이 시간대로는 사진의 촬영 시각을 읽을 수 없습니다. 다른 시간대를 고르세요."); return
        }
        let edit = inPlaceEdits.begin(photo: photoID)
        setCaptureTimes([photoID: next], name: "시간대 바꾸기", undoManager: undoManager) { [weak self] in
            guard let self, self.inPlaceEdits.isCurrent(edit) else { return }
            self.offerCameraZoneFollowUp(for: record, zoneID: zoneID, repeated: next.repeatedTime)
        }
    }

    private func offerCameraZoneFollowUp(for record: PhotoRecord, zoneID: String?, repeated: ClockParameters.RepeatedTime) {
        guard let camera = record.metadata.camera, !camera.isEmpty else { return }
        let clocks = snapshot?.temporal
        // Within the open trip, as the time-shift question is: a camera roll spanning other trips leaves
        // their photos, which are not on screen and not recalculated, as they are.
        let trip = tripWorkspace.map { Set($0.photos.map(\.id)) }
        let others = photos.filter { other in
            trip?.contains(other.id) != false && other.id != record.id && other.sourceID == record.sourceID && other.metadata.camera == camera && other.metadata.capturedAt != nil
                && clocks?.clockParameters(for: other.id)?.timeZoneID != zoneID
                && clocks?.clockParameters(for: other.id)?.reportedCaptureTime == nil && clocks?.clockParameters(for: other.id)?.estimatedCaptureTime == nil
        }
        var settings: [UUID: ClockParameters?] = [:]
        for other in others {
            let current = clocks?.clockParameters(for: other.id), zoned = ClockParameters.zoned(current, zoneID)
            let next = ClockParameters(timeZoneID: zoned.timeZoneID, repeatedTime: repeated, offsetSeconds: zoned.offsetSeconds,
                driftPPM: zoned.driftPPM, anchor: zoned.anchor)
            if (try? CameraClock.resolve(other.metadata, parameters: next))?.corrected != nil { settings[other.id] = next }
        }
        guard !settings.isEmpty else { return }
        let zone = zoneID.map { PhotoInfoText.zoneName($0, at: Date()) } ?? String(localized: "사진에 기록된 시간대")
        inPlaceEdits.offer(EditFollowUp(site: .inspector(record.id), question: String(localized: "같은 카메라 사진 \(String(describing: TripStatistics.grouped(settings.count)))장도 \(String(describing: zone))로 읽을까요?"),
            acceptTitle: String(localized: "모두 바꾸기"), declineTitle: String(localized: "이 사진만"), recommendsAccept: true) { [weak self] undo in
            self?.setCaptureTimes(settings, name: "같은 카메라 시간대 바꾸기", undoManager: undo)
        })
    }
}

/// "2시간 늦출까요" / "30분 앞당길까요": how far a time moved, in the owner's words.
enum RecallShiftText {
    static func text(_ seconds: TimeInterval) -> String {
        let minutes = Int((abs(seconds) / 60).rounded())
        let days = minutes / 1440, hours = minutes % 1440 / 60, rest = minutes % 60
        var parts: [String] = []
        if days > 0 { parts.append(AppLanguage.days(days)) }
        if hours > 0 { parts.append(String(localized: "\(String(describing: hours))시간")) }
        if rest > 0 || parts.isEmpty { parts.append(minutes == 0 ? String(localized: "\(String(describing: Int(abs(seconds).rounded())))초") : String(localized: "\(String(describing: rest))분")) }
        let span = parts.joined(separator: " ")
        return seconds > 0 ? String(localized: "\(String(describing: span)) 늦출까요") : String(localized: "\(String(describing: span)) 앞당길까요")
    }
}
