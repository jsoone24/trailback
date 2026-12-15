import AppKit
import JourneyCore

/// The gap's 사진 (틈의 사진 넣기): photos the owner took out of the trip near the gap's time, and library
/// photos taken between the items either side, put into the itinerary right there with one click. A
/// photo whose own time lies outside the gap takes an estimated time there (`landingTimes`, shown as
/// "≈14:32") and then the place is asked about; joining the trip and that time are one undo step.
extension ArchiveStore {
    /// What the 사진 strip offers for the gap `window` of the open trip (`TripGapPhotos`), read behind the
    /// screen from the library as it is now.
    func gapPhotoCandidates(window: DateInterval) async -> [TripGapPhotos.Candidate] {
        guard let snapshot, let workspace = tripWorkspace, !workspace.isHistorical else { return [] }
        let trip = workspace.revision.trip, members = Set(trip.photoIDs)
        return await Task.detached(priority: .userInitiated) {
            let catalog = TripPhotoPeriodCatalog.make(photos: snapshot.photos, temporal: snapshot.temporal, trips: snapshot.trips,
                                                      tripID: trip.id, members: members, zones: [])
            return TripGapPhotos.candidates(times: catalog.times, members: members, takenOut: catalog.takenOut,
                                            elsewhere: catalog.elsewhere, window: window)
        }.value
    }

    /// Puts `candidate` into the open trip at `gap` of `day` ("사진 넣기", one ⌘Z step). `window` is the
    /// gap's span: a photo taken inside it stands there by its own time; another takes the gap's time as
    /// an estimate once it is in the trip, and 위치도 인접 사진과 맞게 수정할까요? follows. Returns false
    /// when it cannot stand there (the photos either side are a second apart).
    @discardableResult
    func insertGapPhoto(_ candidate: TripGapPhotos.Candidate, at gap: ItineraryGap, window: DateInterval, in day: TripRecallDay,
                        undoManager: UndoManager?) -> Bool {
        guard let workspace = tripWorkspace, !workspace.isHistorical, !workspace.revision.trip.photoIDs.contains(candidate.id) else { return false }
        let id = candidate.id, name = "사진 넣기"
        let undo = undoManager ?? NSApp.keyWindow?.undoManager
        var setting: ClockParameters?
        if !TripGapPhotos.standsInGap(candidate.time, after: window.start, before: window.end) {
            guard let time = landingTimes(1, at: gap).first else {
                status = String(localized: "사진이 너무 가까운 시각이라 그 사이에는 넣을 수 없습니다")
                return false
            }
            // An estimate cannot carry a clock offset or a typed time (`CameraClock`): it replaces the
            // photo's clock record, which ⌘Z puts back as it was.
            setting = ClockParameters(timeZoneID: day.timeZoneID(at: time, fallback: workspace.revision.trip.timeZoneID), estimatedCaptureTime: time)
        }
        let edit = inPlaceEdits.begin(photo: id)
        // Read before the time changes: a reviewed estimate no longer holds once it has.
        let place = gapPlaceKind(id)
        let run = GapInsertRun(photoID: id, day: day, tripID: workspace.revision.trip.id, setting: setting,
                               previousClock: snapshot?.temporal.clockParameters(for: id))
        queueGapStep(run, puts: true, name: name) { [weak self] in
            guard let self, self.inPlaceEdits.isCurrent(edit) else { return }
            if setting == nil { self.showPhotoInItinerary(id); return }
            self.followTimeChange(of: [id], by: 0, oldDay: nil, plainShift: false, places: [id: place],
                                  placeQuestion: String(localized: "위치도 인접 사진과 맞게 수정할까요?"))
        }
        if let undo { registerGapStep(run, undo: undo, name: name, puts: false) }
        return true
    }

    /// Registers the step that puts `run`'s photo in (`puts`) or takes it out again; its own undo is
    /// the opposite step, registered while it runs so that it becomes the redo, and so on.
    private func registerGapStep(_ run: GapInsertRun, undo: UndoManager, name: String, puts: Bool) {
        undo.registerUndo(withTarget: self) { store in
            // A step taken back asks nothing about the edit it takes back.
            _ = store.inPlaceEdits.begin(photo: nil)
            store.registerGapStep(run, undo: undo, name: name, puts: !puts)
            store.queueGapStep(run, puts: puts, name: name)
        }
        undo.setActionName(String(localized: String.LocalizationValue(name)))
    }

    /// After `run`'s steps before it: puts the photo into the trip and then, once it is in, writes its
    /// estimated time (`then` follows that, or the joining when the photo keeps its own time); or takes
    /// it out and then puts its clock record back. The time is written only once the photo is in, so a
    /// failed or dropped save leaves the library as it was. Dropped when the library or trip changed.
    private func queueGapStep(_ run: GapInsertRun, puts: Bool, name: String, then: (@MainActor () -> Void)? = nil) {
        let session = session
        run.next { [weak self] in
            guard let self, let session, self.session === session, self.tripWorkspace?.revision.trip.id == run.tripID else { return }
            let id = run.photoID
            if puts {
                // A photo given a time here is recalculated once, by the time's write (`recalculateDays`); one
                // keeping its own time by the change itself.
                guard await self.membershipLands(adding: [id], removing: [], days: run.setting == nil ? [run.day] : [], timeFollows: run.setting != nil) else { return }
                guard let setting = run.setting else { then?(); return }
                run.clockWritten = true
                // The first time it is a new edit, with its question; a redo is a replay.
                self.setCaptureTimes([id: setting], name: name, undoManager: nil, unregistered: then == nil ? .replay : .edit, then: then)
            } else {
                let left = await self.membershipLands(adding: [], removing: [id], days: [run.day])
                // A photo that could not be taken out keeps the time it stands at.
                guard run.clockWritten, left || self.tripWorkspace?.revision.trip.photoIDs.contains(id) == false else { return }
                run.clockWritten = false
                self.setCaptureTimes([id: run.previousClock], name: name, undoManager: nil, unregistered: .replay)
            }
        }
    }

    /// Changes the open trip's photos with no undo of its own, and says once the change is saved and
    /// read back, or that it did not land.
    @discardableResult
    private func membershipLands(adding: Set<UUID>, removing: Set<UUID>, days: [TripRecallDay], timeFollows: Bool = false) async -> Bool {
        await withCheckedContinuation { continuation in
            changeTripMembership(removing: removing, adding: adding, days: days, restoring: [], undoManager: nil,
                                 landed: MembershipLanding { continuation.resume(returning: $0) }, timeFollows: timeFollows)
        }
    }

    /// What the photo's place is as the library holds it, read the way the map reads it
    /// (`PlaceKind(_ basis:)` for a photo already in the trip).
    private func gapPlaceKind(_ id: UUID) -> PlaceKind {
        guard let record = photo(id), let temporal = snapshot?.temporal else { return .none }
        switch temporal.mapPosition(for: record).basis {
        case .reviewedEstimate, .proposal: return .estimated
        case .embedded, .humanAnchor: return .recorded
        case .unknown: return .none
        }
    }
}

/// Says once whether a change of the open trip's photos landed (`changeTripMembership`); one dropped
/// unsaid, because its work never ran, says no.
final class MembershipLanding: @unchecked Sendable {
    private var body: (@Sendable (Bool) -> Void)?
    init(_ body: @escaping @Sendable (Bool) -> Void) { self.body = body }
    func say(_ landed: Bool) { let body = self.body; self.body = nil; body?(landed) }
    deinit { body?(false) }
}

/// One 사진 넣기 with its undos and redos: each step starts after the one before it has ended, so ⌘Z
/// pressed while the photo is still being saved into the trip takes it out once it is in, and puts its
/// time back with it.
@MainActor private final class GapInsertRun {
    let photoID: UUID
    let day: TripRecallDay
    let tripID: UUID
    /// The gap's time as an estimate; nil when the photo stands there by its own time.
    let setting: ClockParameters?
    /// The photo's clock record before it was put in (nil: its camera's own time).
    let previousClock: ClockParameters?
    /// The estimate is in the library now.
    var clockWritten = false
    private var last: Task<Void, Never>?
    init(photoID: UUID, day: TripRecallDay, tripID: UUID, setting: ClockParameters?, previousClock: ClockParameters?) {
        self.photoID = photoID; self.day = day; self.tripID = tripID; self.setting = setting; self.previousClock = previousClock
    }
    func next(_ work: @escaping @MainActor () async -> Void) {
        let before = last
        last = Task { @MainActor in
            await before?.value
            await work()
        }
    }
}
