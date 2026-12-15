import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import JourneyCore

@MainActor @Observable
final class ArchiveStore {
    var snapshot: LibrarySnapshot? {
        didSet {
            snapshotGeneration &+= 1
            // Handed over by `install` for this very snapshot; any other assignment works them out here,
            // again only for the photos whose metadata or clock changed since the last snapshot.
            let handed = installing.flatMap { $0.indexes.matches(snapshot) ? $0 : nil }
            installing = nil
            // What is assigned is the newest: a read started before it is older and is not installed.
            if let handed { installedRead = handed.read } else { snapshotReads &+= 1; installedRead = snapshotReads }
            let derived = handed?.indexes ?? SnapshotIndexes(snapshot, reusing: photoCaptureDisplayIndex)
            // The last snapshot and its indexes (tens of thousands of records) are let go of behind the screen.
            let retired = (oldValue, photoCaptureDisplayIndex, photosByID)
            photoCaptureDisplayIndex = derived.captureDisplay
            photoSubjects = snapshot?.subjectsByPhoto ?? [:]
            photosByID = derived.photosByID
            Task.detached(priority: .background) { withExtendedLifetime(retired) {} }
        }
    }
    /// A library snapshot read with the indexes that go with it, worked out behind the screen, and the
    /// place of its read among the others. The indexes live only as long as this value.
    struct PreparedSnapshot: Sendable {
        let snapshot: LibrarySnapshot
        fileprivate let read: UInt64
        fileprivate let session: LibrarySession?
        fileprivate let indexes: SnapshotIndexes
    }
    /// Reads the library's snapshot and works out its indexes behind the screen, so installing it does
    /// not hold the window for a large library. Its place among the reads is taken before the library
    /// is asked.
    func prepareSnapshot(_ session: LibrarySession) async throws -> PreparedSnapshot {
        snapshotReads &+= 1
        let read = snapshotReads
        return await prepare(try await session.snapshot(), read: read, session: session)
    }
    /// The indexes of `snapshot` worked out behind the screen, the snapshot taking the place `read`.
    private func prepare(_ snapshot: LibrarySnapshot, read: UInt64, session: LibrarySession?) async -> PreparedSnapshot {
        let previous = photoCaptureDisplayIndex
        let indexes = await Task.detached(priority: .userInitiated) { SnapshotIndexes(snapshot, reusing: previous) }.value
        return PreparedSnapshot(snapshot: snapshot, read: read, session: session, indexes: indexes)
    }
    /// Shows a prepared snapshot unless one read after it is already shown or another library opened
    /// meanwhile: two reads that overlap never put the older one back over the newer.
    @discardableResult func install(_ prepared: PreparedSnapshot) -> Bool {
        guard prepared.read >= installedRead, prepared.session == nil || prepared.session === session else { return false }
        installing = prepared
        snapshot = prepared.snapshot
        return true
    }
    /// Reads the library again and shows it (`prepareSnapshot`, then `install`); returns what is shown after.
    @discardableResult func reloadSnapshot(_ session: LibrarySession) async throws -> LibrarySnapshot? {
        install(try await prepareSnapshot(session))
        return snapshot
    }
    /// Set only between `install` and the assignment of `snapshot` it makes.
    @ObservationIgnored private var installing: PreparedSnapshot?
    /// Reads started so far, and the place of the snapshot shown now.
    @ObservationIgnored private var snapshotReads: UInt64 = 0
    @ObservationIgnored private var installedRead: UInt64 = 0
    @ObservationIgnored private var snapshotGeneration: UInt64 = 0
    @ObservationIgnored private var connectionCheck: Task<Void, Never>?
    /// Every photo by its id, so a view showing one photo does not search the whole library.
    private(set) var photosByID: [UUID: PhotoRecord] = [:]
    func photo(_ id: UUID?) -> PhotoRecord? { id.flatMap { photosByID[$0] } }
    var photoSubjects: [UUID: [PhotoSubject]] = [:]
    var photoCaptureDisplayIndex = PhotoCaptureDisplayIndex(photos:[],clockRevisions:[])
    var libraryURL: URL?
    var navigation: String? = "all" {
        didSet {
            // The link to the last import's result stays on the status line until the owner moves on.
            if navigation != oldValue, !showsReport { importReport = nil }
            if navigation != oldValue { dismissStatusFailure() }
            if navigation != "all" { importSelection = nil }
            if navigation != "ai" { aiRecallReturnTripID = nil }
        }
    }
    /// Requests from the 여행 menu in the menu bar; the trip screen presents the sheet and clears it.
    enum TripMenuRequest { case book, previousDay, nextDay, journalAtDayEnd }
    var tripMenuRequest: TripMenuRequest?
    /// A trip to delete or a photo folder to take out of the library, waiting for the owner's answer.
    enum LibraryRemoval: Equatable { case trip(UUID), folder(UUID) }
    struct RemovalConfirmation { let title: String; let message: String; let action: String }
    var pendingRemoval: LibraryRemoval?
    /// The library on its way to the screen, so the window can name it instead of offering to make one.
    private(set) var openingLibraryURL: URL?
    /// Until the launch has tried the library used last time.
    private(set) var awaitsLastLibrary = ArchiveStore.remembersLibrary && UserDefaults.standard.data(forKey: ArchiveStore.bookmarkKey) != nil
    /// Choosing a photo ends the selection of a hop: the menu bar acts on one or the other.
    var selectedPhotoID: UUID? {
        didSet {
            if selectedPhotoID != nil, itinerary.selectedHop != nil { itinerary.selectedHop = nil }
            if selectedPhotoID != nil, itinerary.namingOther != nil { itinerary.namingOther = nil }
            if selectedPhotoID != oldValue { inPlaceEdits.selectionChanged(to: selectedPhotoID) }
        }
    }
    /// Opening a photo large is something else than the edit before it: its question is let go.
    var photoPreviewPhoto: PhotoRecord? { didSet { if photoPreviewPhoto != nil, oldValue == nil { inPlaceEdits.clear(); itinerary.newRun.cancel() } } }
    var search = ""
    var calendarDayKey: String?
    var photoDateMode: PhotoDateMode = .all
    /// The photo information panel stays as the owner left it, across photos, screens and launches.
    var showsInspector = UserDefaults.standard.bool(forKey: "shell.showsInspector") {
        didSet { UserDefaults.standard.set(showsInspector, forKey: "shell.showsInspector") }
    }
    var groupsRAWCompanions = true
    var previewRevision = 0
    var canCancel = false
    /// How the running task shows: not at all in its first moments, then on the status line, or,
    /// for work the screen must wait for (making, opening or relinking a library), as a bar that locks the window.
    enum BusyDisplay { case hidden, statusLine, window }
    private(set) var busyDisplay = BusyDisplay.hidden
    /// The running task copies files (an import or a backup), so quitting asks first.
    private(set) var copyingWork: CopyingWork?
    /// 멈추고 종료 was chosen: the work is stopping and Journey quits once it has, so a second ⌘Q does not ask again.
    @ObservationIgnored var quitsAfterCopyStops = false
    /// The window was closed during an import or a backup and 계속 was chosen: Journey quits once the work ends.
    @ObservationIgnored var quitsWhenCopyEnds = false
    /// What background work waits on: every source of owner work below reports to it.
    let ownerWork = OwnerWork()
    var isBusy = false {
        didSet {
            if isBusy { photoWatching.pauseCurrentWork() }
            ownerWork.set(.libraryTask, active: isBusy)
        }
    }
    /// The running task leaves day records alone (a route being worked out), so writing saves through it.
    private(set) var busyWorkSparesJournals = false
    /// Saving a day record waits for the running task: only work that may change day records holds it.
    var journalSavesWait: Bool { isBusy && !busyWorkSparesJournals }
    var progress = 0.0
    var progressIsDeterminate = false
    var activity = ""
    /// The count behind a route step's percentage on the task line, for the line's help.
    var activityHelp: RouteCalculationSteps.LineHelp?
    /// What fetching the open trip's missing map areas would take, while the owner is asked whether to.
    var mapDataEstimate: OpenStreetMapFetchEstimate?
    /// The trip whose whole-trip 경로 다시 찾기 waits on the owner: no offline map is connected, and the run
    /// would send the trip's area boxes to the OpenStreetMap server.
    var publicServerAsk: UUID?
    /// Trips whose missing map areas were offered after a route run, so the offer comes once.
    @ObservationIgnored var mapDataOfferedTripIDs: Set<UUID> = []
    /// What was just done, on the window's status line. It leaves by itself after a few seconds;
    /// a failure stays until something else is reported, the owner has read it, or the screen changes.
    var status = "" { didSet { scheduleStatusClear() } }
    @ObservationIgnored private var statusClear: Task<Void, Never>?
    var importReport: ImportReport?
    var importSelection: Set<UUID>?
    var showsReport = false
    /// 이 사진으로 여행 만들기… was pressed in the import report: the new trip opens once the report has closed.
    var opensTripAfterReport = false
    var selectedEvidenceID: UUID?
    var selectedObservationID: UUID?
    /// The 이어서 묻기 of in-place edits and their writes on the way (ArchiveStore+InPlaceEdits).
    let inPlaceEdits = InPlaceEditState()
    var proposedGeotag: GeotagProposal?
    var selectedTripID: UUID? {
        didSet {
            if selectedTripID != oldValue { dismissStatusFailure() }
            // Remembered per library: the next launch opens on this trip.
            if let selectedTripID, let library = session?.manifest.id {
                Self.rememberLastTrip(selectedTripID, of: library)
            }
        }
    }
    /// The last trip of the few libraries opened most recently, newest first, as "library=trip" in one
    /// key: a key per library grew without end (every library ever made left one) and made each write
    /// of the app's preferences slower.
    static let lastTripsKey = "shell.lastTrips"
    static let rememberedLibraries = 16
    static func rememberLastTrip(_ trip: UUID, of library: UUID, defaults: UserDefaults = .standard) {
        let prefix = library.uuidString + "=", entry = prefix + trip.uuidString
        let kept = defaults.stringArray(forKey: lastTripsKey) ?? []
        guard kept.first != entry else { return }
        defaults.set(Array(([entry] + kept.filter { !$0.hasPrefix(prefix) }).prefix(rememberedLibraries)), forKey: lastTripsKey)
        if defaults.object(forKey: lastTripKey(library)) != nil { defaults.removeObject(forKey: lastTripKey(library)) }
    }
    static func lastTrip(of library: UUID, defaults: UserDefaults = .standard) -> UUID? {
        let prefix = library.uuidString + "="
        let found = (defaults.stringArray(forKey: lastTripsKey) ?? []).first { $0.hasPrefix(prefix) }
        return (found.map { String($0.dropFirst(prefix.count)) } ?? defaults.string(forKey: lastTripKey(library)))
            .flatMap(UUID.init(uuidString:))
    }
    /// The earlier one-key-per-library form, still read until that library's trip is chosen again.
    private static func lastTripKey(_ library: UUID) -> String { "shell.lastTrip." + library.uuidString }
    var selectedTripAnalysisID: UUID?
    var tripWorkspace: TripWorkspace? {
        didSet {
            tripWorkspaceGeneration &+= 1
            // Times written in place stand in the itinerary until this read shows them.
            inPlaceEdits.confirmTimes(in: tripWorkspace)
            // The maps' caches are worked out from the workspace too: a changed one redraws them even
            // when its lines are the same.
            if tripWorkspace != oldValue { recallMapGeneration &+= 1 }
            tripPhotoIDs = Set(tripWorkspace?.revision.trip.photoIDs ?? [])
            // A selection follows its move from the last analysis worked out for the trip, read with the positions
            // it was made from: a stale workspace shown meanwhile has the new revision's positions.
            if let workspace = tripWorkspace, workspace.analysis != nil, !workspace.isAnalysisStale, !workspace.isHistorical {
                if workspace.analysis?.id != lastAnalyzedWorkspace?.analysis?.id { followItinerarySelection(from: lastAnalyzedWorkspace) }
                lastAnalyzedWorkspace = workspace
            } else if tripWorkspace?.revision.trip.id != lastAnalyzedWorkspace?.revision.trip.id {
                lastAnalyzedWorkspace = nil
            }
        }
    }
    /// The open trip's last workspace whose analysis was current (`followItinerarySelection`).
    @ObservationIgnored private var lastAnalyzedWorkspace: TripWorkspace?
    /// The open trip's photos, for a quick check per photo (read with `tripWorkspace`, which it follows).
    @ObservationIgnored private(set) var tripPhotoIDs: Set<UUID> = []
    /// Counts each new trip workspace: what is worked out from the photos alone (the trip's days, its
    /// airports) is worked out again only when it changes, not with every refresh of the map's lines.
    @ObservationIgnored private(set) var tripWorkspaceGeneration: UInt64 = 0
    /// Photos `settleOwnerBlockPlaces` has placed this run, until the library reads their places back.
    @ObservationIgnored var settledBlockPhotoIDs: Set<UUID> = []
    /// The trip whose photo places (`photoPlacementChoices`, estimates) have been read in.
    @ObservationIgnored var placementsReadTripID: UUID?
    /// The photo placements being worked out; a newer reload cancels it, so one refresh after another
    /// does not leave several fusions taking the cores, and an older one never overwrites a newer one.
    @ObservationIgnored var placementRun: Task<Void, Never>?
    // Every presentation path (trip menu, photo, route endpoint) shares the same
    // foreground priority. Tokens prevent a dismissing sheet from clearing another.
    var metadataReviewPresentations = Set<UUID>()
    var recallOpening: RecallOpeningState? { didSet { ownerWork.set(.tripOpening, active: isOpeningTrip) } }
    @ObservationIgnored var recallOpeningTask: Task<Void, Never>?
    @ObservationIgnored var recallOpeningToken: UUID?
    @ObservationIgnored var recallOpeningSelection: RecallOpeningSelection?
    /// Counts the openings the trip screen started, so a request made off that screen waits for the
    /// screen's own opening rather than acting on the workspace kept from an earlier visit.
    @ObservationIgnored var recallOpeningsStarted: UInt64 = 0
    /// Modes ruled out of a day as the owner chose them last, until the saved record says the same.
    var pendingDayUnusedModes: [DayModeKey: Set<TravelMode>] = [:]
    /// The saves of those choices, one after another, and the one recalculation that follows them.
    @ObservationIgnored var dayUnusedModeWrites: Task<Void, Never>?
    @ObservationIgnored var dayUnusedModeRecalculation: Task<Void, Never>?
    /// The days, of any trip, whose route waits to be worked out again for those choices.
    @ObservationIgnored var dayUnusedModeDays: [DayModeKey: TripRecallDay] = [:]
    /// Counts those recalculations, so a test can see several choices end in one.
    @ObservationIgnored var dayUnusedModeRecalculations = 0
    var recallMapState: RecallMapWorkspace? {
        didSet {
            // A refresh that reads back the same lines leaves the maps as they are.
            guard recallMapState != oldValue else { return }
            recallMapGeneration &+= 1
            // The itinerary groups photos by the moves the owner reviewed; lines matched behind the
            // screen change nothing there, so they leave this as it is.
            var hasher = Hasher()
            hasher.combine(recallMapState?.tripRevisionID); hasher.combine(recallMapState?.analysisID)
            for layer in recallMapState?.map.layers ?? [] where layer.kind == .reviewedHypothesis { hasher.combine(layer.id) }
            let signature = hasher.finalize()
            if signature != recallReviewedMapSignature { recallReviewedMapSignature = signature }
            var spans: [UUID: DateInterval] = [:], modes: [UUID: Set<TravelMode>] = [:]
            for layer in recallMapState?.map.layers ?? [] {
                guard let id = layer.ownerRouteID else { continue }
                spans[id] = DateInterval(start: layer.start, end: max(layer.start, layer.end))
                // A leg no road joined says no mode: it keeps the route in one mode.
                modes[id, default: []].formUnion(layer.manualMode.map { [$0] } ?? [])
            }
            if spans != ownerRouteSpans { ownerRouteSpans = spans }
            let joins = spans.filter { (modes[$0.key]?.count ?? 0) <= 1 }.values.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            if joins != ownerRouteJoinSpans { ownerRouteJoinSpans = joins }
            let lines = RecallDrawnRoute.lines(recallMapState?.map.layers ?? [])
            if lines != ownerRouteLines { ownerRouteLines = lines }
        }
    }
    /// The routes the owner drew, by chain, with the time each stands for on the maps now.
    private(set) var ownerRouteSpans: [UUID: DateInterval] = [:]
    /// The times of the routes the owner drew in one mode: each counts as the owner's join of the moves it
    /// covers, when it covers two or more (`RecallItineraryGroups.ownerRuns`).
    private(set) var ownerRouteJoinSpans: [DateInterval] = []
    /// The routes the owner drew as the itinerary reads them, earliest first: a route drawn where the app
    /// found no move gets a line of its own there (`RecallDrawnRoute.unclaimed`).
    private(set) var ownerRouteLines: [RecallDrawnRoute] = []
    /// The owner's joins and cuts of the open trip's moves in force (`RecallMoveJoin`), oldest first, each
    /// over the span its photos give: read from the library when the trip's details are and after each change.
    var moveJoinSpans: [RecallMoveJoin.Active] = []
    /// Changes only when the moves the owner reviewed on the map change.
    private(set) var recallReviewedMapSignature = 0
    @ObservationIgnored var recallChronologyRequest = UUID()
    private(set) var recallMapGeneration: UInt64 = 0
    /// Draws the maps again for a change they read from outside their lines, such as a photo's placement.
    func redrawRecallMap() { recallMapGeneration &+= 1 }
    /// Route matching that runs behind the screen after a whole-trip calculation.
    var refineActivity = ""
    /// The count behind the refinement line's percentage, for the line's help.
    var refineActivityHelp: RouteCalculationSteps.LineHelp?
    var refineProgress = 0.0
    var refineDeterminate = false
    /// The matching running behind the screen and the runs queued after it (`startRouteRefinement`,
    /// `startRouteRefinementAfterCurrent`).
    let backgroundMatching = BackgroundRouteMatching()
    /// The moves whose road for the owner's mode was looked for on opening a trip this run (`followMissingOwnerRoads`).
    @ObservationIgnored var ownerRoadSearches = Set<UUID>()
    /// The modes just saved on hops while their saves are written, and the road and train follow-ups
    /// waiting for them (`saveHopMode`, `followSavedHopMode`).
    let hopModeSaves = HopModeSaves()
    /// Whether 경로 다시 찾기 is still matching roads behind the screen. Stored, not read from the line's
    /// words: the toolbar and the menus that read it then redraw when a run starts or ends, not with
    /// every count.
    var isRefiningRoute = false
    /// The trip that run works on, which its sidebar row marks.
    var refiningTripID: UUID?
    /// The 경로 다시 찾기 whose step the task line and the refinement line show, and what each last showed.
    @ObservationIgnored var taskRouteRun: UUID?
    @ObservationIgnored var refineRouteRun: UUID?
    @ObservationIgnored var taskRouteShown: RouteCalculationSteps.Shown?
    @ObservationIgnored var refineRouteShown: RouteCalculationSteps.Shown?
    /// Photos the app moved (fusion estimate) or set aside as impossible, and the owner's decisions.
    var photoEstimates: [UUID: GeoCoordinate] = [:]
    /// Of those, photos without a position placed on a flight line by when they were taken in the air.
    var flightPathPhotoIDs: Set<UUID> = []
    /// What the open trip's photos say about its flights: those seen in a cabin in flight, and the
    /// landings in-flight screens give, and those seen anywhere else (`LibrarySession.flightEvidence`). The map places photos with them too.
    var flightCabinPhotoIDs: Set<UUID> = []
    var flightGroundPhotoIDs: Set<UUID> = []
    /// The scene the local model read in each of the open trip's photos (`PhotoFixFusion.FlightModes.scenes`).
    var photoSceneSettings: [UUID: String] = [:]
    /// The open trip's ticketed flights as its photos tell them (`PhotoFixFusion.ticketPhases`).
    var ticketFlights: [PhotoFixFusion.TicketPhases] = []
    /// Photos placed by the place their text names (`LibrarySession.signPlacements`).
    var signPlacedPhotos: [UUID: GeoCoordinate] = [:]
    var flightScreenLandings: [Date] = []
    /// The flights the open trip's tickets name (`LibrarySession.flightTickets`): a flight that stops at one's destination is drawn as two.
    var flightTickets: [FlightTicketLeg] = []
    var impossiblePhotoIDs: Set<UUID> = []
    var photoPlacementChoices: [UUID: PhotoPlacementChoice.Choice] = [:]
    /// The open trip's 임시 보관함, in the order photos were put in (ArchiveStore+HoldingTray). Its photos
    /// stand nowhere on the maps, so a change redraws them.
    var trayPhotoIDs: [UUID] = [] { didSet { if trayPhotoIDs != oldValue { recallMapGeneration &+= 1 } } }
    /// The trip `trayPhotoIDs` belongs to, and the tray writes of each trip still on their way to the
    /// library: until a trip's last is read back, what its tray shows wins.
    @ObservationIgnored var trayTripID: UUID?
    @ObservationIgnored var trayWrites: [UUID: Int] = [:]
    /// Counts the tray's changes on screen, so a read of the library started before one never undoes it.
    @ObservationIgnored var trayGeneration = 0
    /// The local model reading the open trip's remaining photo scenes in the background.
    var sceneActivity = ""
    /// The owner paused the background reading from the status line: nothing is read until they resume
    /// it there (or turn 사진 장면 읽기 on again in Settings). What was read is kept, and a resumed run
    /// reads only the photos still unread. For this run of the app only.
    var sceneReadingPaused = false
    @ObservationIgnored var sceneReading: Task<Void, Never>?
    /// Photos of the open trip whose camera clock the kept light readings doubt, with the inferred
    /// words 사진 정보 adds to the camera line. Empty while 사진 장면 읽기 is off.
    var photoClockDoubts: [UUID: String] = [:]
    /// The same doubts as one suggestion row per camera, on the first day with that camera's photos.
    var clockDoubtRows: [ClockDoubtRow] = []
    /// The landmark visits whose photos the local model has read as far as it could: not looked at again
    /// until a route search finds the visits anew.
    @ObservationIgnored var landmarksCheckedFor: UUID?
    /// When the scenes kept meanwhile were last looked for (`applyNewScenes`), for its interval.
    @ObservationIgnored var scenesApplyCheckedAt: Date?
    /// The idle work that finds the open trip's landmark visits when none are kept, and the trips it was
    /// started for in this run (once each: a trip without the place store is not asked again until a route search).
    @ObservationIgnored var landmarkRecognition: Task<Void, Never>?
    /// The kind of offline-store block an idle reader last put on the status line (see `noteIdleStoreBlock`).
    @ObservationIgnored var idleStoreBlockNoted: OfflineStoreAccess.Block?
    @ObservationIgnored var landmarkRecognitionStarted: Set<UUID> = []
    /// How the idle readers ask for the place store (tests replace it), and the asking again that starts them
    /// anew once a drive macOS had not answered about has answered (`retryIdleReadersWhenDriveAnswers`).
    @ObservationIgnored var readPlaceStore: @Sendable () async -> OfflineStoreAccess.Resolution<OfflinePlaceStore> = { await ArchiveStore.placeAccess() }
    @ObservationIgnored var idleStoreRetry: Task<Void, Never>?
    @ObservationIgnored var idleStoreRetryDelays: [Duration] = [.seconds(5), .seconds(30), .seconds(120)]
    /// Places the text in the open trip's unplaced photos names (간판 글자로 추정), and the reading behind them.
    var signPlaceSuggestions: [UUID: SignPlaceSuggestion] = [:]
    @ObservationIgnored var signReading: Task<Void, Never>?
    /// The scenes read under an older question, asked again after the signs (`rereadStaleScenesWhenIdle`).
    @ObservationIgnored var staleSceneReading: Task<Void, Never>?
    /// A moved photo whose recorded and estimated positions the map shows side by side.
    var mapComparePhoto: UUID?
    /// A save of the day's record written in the itinerary is running (it does not lock the window).
    var journalSaving = false
    /// The earlier photo times chosen in the inspector that wait for the running work (`restoreClock`).
    @ObservationIgnored var clockRestoresWaiting: Set<UUID> = []
    /// A day's record is being opened for writing in the itinerary (that does not lock the window either).
    var journalOpening = false
    /// A request from the day's story to show one photo's place up close on the map.
    var mapPhotoZoom: (photoID: UUID, token: UUID)?
    func showPhotoOnMap(_ id: UUID) { selectedPhotoID = id; mapPhotoZoom = (id, UUID()) }
    /// A request from the itinerary to show a stretch of the trip on the map: the day's map zooms to
    /// the part drawn between `start` and `end` and, with `highlight`, makes it glow once before
    /// returning to the view the owner had.
    var mapSpanFocus: MapSpanFocus?
    /// A request from the itinerary to show one place mark (`RecallPlaceMapMark.id`) up close on the map.
    var mapPlaceFocus: (markID: String, coordinate: GeoCoordinate, token: UUID)?
    func showPlaceOnMap(markID: String, coordinate: GeoCoordinate) {
        mapPlaceFocus = (markID, coordinate, UUID())
    }
    func showSpanOnMap(start: Date, end: Date, highlight: Bool) {
        mapSpanFocus = MapSpanFocus(start: start, end: end, highlight: highlight, token: UUID())
    }
    /// A request from the map to bring one photo into view in the itinerary, shown large there.
    var itineraryPhotoFocus: (photoID: UUID, token: UUID)?
    func showPhotoInItinerary(_ id: UUID) {
        // The newest request wins: a list built later shows this photo, not the move asked for before.
        itinerary.expireRequests(focus: nil, reveal: recallTimelineRevealRequest)
        selectedPhotoID = id; itineraryPhotoFocus = (id, UUID())
    }
    /// The map asks the itinerary to show the move or place it selected (`selectedTripCandidateID`,
    /// `recallRevealPiece`); the photo it asked for before is answered.
    func requestItineraryReveal() {
        itinerary.expireRequests(focus: itineraryPhotoFocus?.token, reveal: nil)
        // The menu bar acts on the move or place now, not on the photo chosen before.
        if selectedPhotoID != nil { selectedPhotoID = nil }
        recallTimelineRevealRequest = UUID()
    }
    /// The itinerary's day placements, ⌘-picked photos and answered map requests for the open trip.
    let itinerary = RecallItineraryState()
    /// The open trip's 위치 and the map's placing mode (ArchiveStore+PlaceStops).
    let placeStopState = RecallPlaceStopState()
    /// Each day's photo bundles as its itinerary laid them out, for the day map to group by.
    let mapBundles = RecallMapBundleBoard()
    /// Each day's lines that stand for several moves on the ground, for the choices made on one of their moves elsewhere.
    let groundLines = RecallGroundLineBoard()
    /// Train rides inferred for the open trip, drawn along the railway.
    var recallRailLines: [RecallRailLine] = [] {
        didSet {
            // Every refresh reads the rides again; the same rides must not make the maps redo their lines.
            guard recallRailLines != oldValue else { return }
            recallMapGeneration &+= 1
            appleRecallDirections.setRailIntervals(recallRailLines.filter { $0.end > $0.start }.map { DateInterval(start: $0.start, end: $0.end) })
        }
    }
    /// Walking paths between two readings around photos without a position that no drawn line joins
    /// (`RecallEstimateOnLine.walkLines`), by the pairs they were looked for: the maps stand those photos on them.
    /// `misfits`: for the pairs no path joins or whose path does not fit their time, which points of the straight line
    /// between the readings lie off every way open on foot (`RecallEstimateOnLine.misfit`).
    var recallEstimateWalks: (key: Int, lines: [RecallEstimateOnLine.Line], misfits: [RecallEstimateOnLine.WalkPair: [Bool]]) = (0, [], [:]) {
        didSet {
            if recallEstimateWalks.key != oldValue.key || recallEstimateWalks.lines != oldValue.lines || recallEstimateWalks.misfits != oldValue.misfits {
                recallMapGeneration &+= 1
            }
        }
    }
    /// The bus lines the place store named for the open trip's road hops (`inferRecallBusLabels`).
    var recallTransitLabels: [RecallTransitLabel] = [] {
        didSet { if recallTransitLabels != oldValue { recallMapGeneration &+= 1 } }
    }
    /// The landmarks the open trip's photos were taken at (`recognizeLandmarkVisits`), with the owner's answers.
    var recallLandmarkVisits: RecallLandmarkVisitSet? {
        didSet { if recallLandmarkVisits != oldValue { recallMapGeneration &+= 1 } }
    }
    /// Named runs of days ("구간") of the open trip, sorted by first day. See ArchiveStore+Chapters.
    var tripChapters: [TripChapter] = []
    let appleRecallDirections = AppleRecallDirections()
    /// Whether the open trip's map search may also ask Apple (`AppleLookupConsent`). Area names never do.
    var appleLookupsPermitted: Bool { AppleLookupConsent.allows(trip: tripWorkspace?.revision.trip.id) }
    let areaNames = RecallAreaNames()
    /// Libraries whose kept place names were already given their other languages this run.
    @ObservationIgnored var placeNamesLocalized = Set<URL>()
    @ObservationIgnored var placeNamesLocalizing = false
    var recallChronology: TripTravelChronology?
    var recallChronologyError = ""
    private(set) var recallAirportChapterGeneration: UInt64 = 0
    var recallAirportChapters: [UUID: RecallAirportChapter] = [:] {
        didSet {
            recallAirportChapterGeneration &+= 1
            var visited = Set<UUID>(), brackets: [UUID: RecallAirportChapter] = [:]
            for chapter in recallAirportChapters.values where visited.insert(chapter.id).inserted {
                for id in chapter.bracketedPhotoIDs { brackets[id] = chapter }
            }
            recallAirportBrackets = brackets
        }
    }
    private(set) var recallAirportBrackets: [UUID: RecallAirportChapter] = [:]
    /// The airport each photo was taken at, by its own position (`RecallAirportChapter.locatedAirports`):
    /// what names its group in the itinerary when no chapter does.
    var recallLocatedAirports: [UUID: AirportPlace] = [:]
    var recallAirportClockComparisons: [AirportPhotoClockComparison] = []
    var recallAirLegs: [RecallAirLegCandidate] = []
    /// The bundled airports with those the last 다시 계산 kept around the open trip (ArchiveStore+OfflineAirports).
    var recallAirportCatalog: AirportCatalog? {
        didSet { if recallAirportCatalog?.sourceDigest != oldValue?.sourceDigest { recallMapGeneration &+= 1 } }
    }
    /// Each flight hop's airports, worked out once for the map and catalog shown (ArchiveStore+OfflineAirports).
    @ObservationIgnored var flightHopTexts: (key: String, texts: [UUID: String?]) = ("", [:])
    var recallAirClockConflicts: [RecallAirClockConflict] = []
    var recallAirLegError = ""
    @ObservationIgnored var recallChronologyKey = ""
    /// The time zone chronology being worked out (or worked out) for one workspace's evidence. Each map
    /// change asks for the chronology again; the same evidence waits for this one instead of starting over.
    /// It is stopped and let go once nothing waits for it and its trip is not on screen; a failed one is not kept.
    @ObservationIgnored var recallChronologyBuild: RecallChronologyBuild?
    /// How the chronology is worked out (a test stands in its own).
    @ObservationIgnored var recallChronologyBuilder: @Sendable (TripWorkspace, [TripTravelChronology.InferredPlace]) throws -> TripTravelChronology = { workspace, inferred in
        try TripTravelChronology.build(workspace: workspace, index: WorldTimeZoneResource.index.get(), inferred: inferred)
    }
    /// Memory warnings let go of what the library keeps for reopening a trip quickly.
    @ObservationIgnored var memoryPressureSource: (any DispatchSourceMemoryPressure)?
    // Date readiness observes the scope even before a chronology exists.
    var recallChronologyTripRevisionID: UUID?
    var recallChronologyAnalysisID: UUID?
    /// The trip as it was when the kept chronology was worked out: while the same trip's next revision or
    /// analysis is worked out, its days are still read from that chronology (`shownRecallChronology`).
    var recallChronologyTrip: TravelTrip?
    /// The kept chronology is a past analysis's, looked back at: it is never read for another workspace.
    var recallChronologyWasHistorical = false
    var selectedTripCandidateID: UUID?
    var recallTimelineRevealRequest: UUID?
    /// The piece of a line clicked on the map: its time, so the itinerary can find its row even when the
    /// move has no row of its own (a flight, a line between photos), and the move it was drawn for.
    var recallRevealPiece: RecallRevealTarget.Piece?
    var tripDraft: TripDraft?
    /// The route being drawn on the day map, if any (`ArchiveStore+RouteDrawing`).
    let routeDrawing = RecallOwnerRouteDraft()
    /// 옮기기 상태 on the day map, if on (`ArchiveStore+MapPlacing`).
    let mapPlacing = RecallMapPlacing()
    /// Routes drawn legs over the library's stored road areas; kept while the areas stay the same.
    @ObservationIgnored var ownerRouteRouter: (library: ObjectIdentifier, router: OwnerRouteLegRouter)?
    /// What was found between each pair of readings (`findEstimateWalks`: the walking path, nil where none
    /// was, and the ground the straight line crosses), for one library and the road areas it held when they were looked for.
    @ObservationIgnored var estimateWalkPaths: (library: ObjectIdentifier?, areas: Set<String>,
        paths: [RecallEstimateOnLine.WalkPair: RecallEstimateOnLine.WalkSearch]) = (nil, [], [:])
    /// Each photo's time and trip day for the photo menus' drawing items, built once per trip state.
    @ObservationIgnored var routeDrawingPhotoDays: (key: String, days: [UUID: (time: Date, dayKey: String)])?
    /// The lit move's two end photos (`hopEndPhotos(movementID:)`), kept per move and trip state.
    @ObservationIgnored var hopEndsCache: (key: String, ends: (start: UUID?, end: UUID?))?
    /// The time filter as the owner left it when a drawing turned it off; it comes back on closing.
    @ObservationIgnored var routeDrawingTimeFilter: Bool?
    /// The road areas being taken from the offline map for the open drawing, one take at a time, and the
    /// faint legs already asked about, so a leg no stored road joins is asked about once.
    @ObservationIgnored var routeDrawingAreaPull: UUID?
    @ObservationIgnored var routeDrawingAskedLegs: Set<RecallOwnerRouteDraft.LegKey> = []
    var recallRoutePartitions: [RecallRoutePartitionState] = []
    var routingState: RoutingSnapshot?
    var routeTripID: UUID?
    var routeWorkspace: TripWorkspace?
    var routeMovementID: UUID?
    var routeDatasetID: UUID?
    var routeMode: RoadMode = .walking
    var routeRadius = 100.0
    var routeIncludedIDs = Set<UUID>()
    var routeProposalID: UUID?
    var routeOptionID: UUID?
    var routePointID: UUID?
    var routeReason = ""
    var networkImportDraft: NetworkImportDraft?
    var routeReviewSource = "road"
    var flightState: FlightRouteSnapshot?
    var flightCandidateContext: RecallAirLegCandidate?
    var flightTripID: UUID?
    var flightWorkspace: TripWorkspace?
    var flightEvidenceID: UUID?
    var flightKind = FlightGeometry.Kind.greatCircleFallback.rawValue
    var flightGap = 120.0
    var flightSpeed = 400.0
    var flightAccuracy = 200.0
    var flightRadius = 50_000.0
    var flightTolerance = 900.0
    var flightIncludedIDs = Set<UUID>()
    var flightProposalID: UUID?
    var flightPointID: UUID?
    var flightReason = ""
    var flightImportDraft: FlightImportDraft?
    var aiState: AIPhotoSnapshot?
    var aiModels: [OllamaModelSummary] = []
    var aiResources: AIHostResourceSnapshot?
    var aiRecallReturnTripID: UUID?
    var aiSelectedJobID: UUID?
    var aiTripID: UUID?
    var aiChapterPhotoHandoff: AIChapterPhotoHandoff?
    var aiIncludesTextTranscription = false
    var aiNotice = ""
    var aiInputIsCurrent: Bool?
    var aiInputNotice = ""
    var showsAISettings = false
    var aiConsentDraft: AIPhotoConsentDraft?
    var aiReviewDraft: AIPhotoReviewDraft?
    var aiRawDraft: AIPhotoRawDraft?
    private(set) var notebookPlaces = RecallNotebookPlaces()
    var notebookMapReveal: (entry: RecallNotebookPlaces.Entry.ID, request: UUID)?
    var journalState: JournalSnapshot? { didSet { notebookPlaces = RecallNotebookPlaces(journalState) } }
    var aiJournalState: AIJournalSnapshot?
    var aiJournalSelectedJobID: UUID?
    var aiJournalNotice = ""
    var aiJournalError = ""
    var aiJournalConsentDraft: AIJournalConsentDraft?
    var aiJournalReviewDraft: AIJournalHumanReviewDraft?
    var aiJournalReferenceDraft: AIJournalReferenceDraft?
    var plannerWorkspace: ItineraryWorkspace? {
        didSet {
            plannerCalendar = plannerWorkspace.flatMap { try? ItineraryCalendar(workspace: $0) }
            if let calendar = plannerCalendar, let first = calendar.days.first, let last = calendar.days.last,
               plannerDate < first.interval.start || plannerDate >= last.interval.end {
                let key = JournalText.day(plannerDate, zoneID: calendar.timeZoneID)
                if !calendar.outsidePeriodDayKeys.contains(key) { plannerDate = calendar.periodStart }
            }
        }
    }
    var plannerCalendar: ItineraryCalendar?
    var plannerLoadedTripID: UUID?
    var plannerDate = Date()
    var plannerResearch: [KnowledgeEntry] = []
    var plannerEditorDraft: ItineraryEditorDraft?
    var plannerCalendarMove: ItineraryCalendarMove?
    var plannerRecoveryDraft: ItineraryEditorDraft?
    var plannerNotice = ""
    var plannerError = ""
    var plannerWantsToQuit = false
    var showsPlannerCloseConfirmation = false
    var journalQuery = ""
    var journalWorkspace: JournalWorkspace?
    var journalChapterRequestDayID: UUID?
    var journalDate = Date()
    var journalEditorDraft: JournalEditorDraft?
    var journalRecoveryDraft: JournalEditorDraft?
    var journalNotice = ""
    var journalError = ""
    var journalWantsToQuit = false
    var showsJournalCloseConfirmation = false
    /// The error alert's title: what could not be done, such as "백업하지 못했습니다".
    var errorTitle = ArchiveStore.genericFailureTitle
    var errorMessage = ""
    /// The untranslated text of the last error, shown only when the owner asks for it.
    var errorTechnical = ""
    var errorRecovery = OwnerErrorText.Recovery.none
    /// The failure behind the status line's current text, kept for its "자세히" disclosure.
    var statusFailure: StatusFailure?
    /// Each recent trip's open day and map cameras, so a trip opens again as the owner left it.
    let recallTripViews: RecallTripViews
    let recallOverviewPresentation: RecallMapPresentation
    let recallDayPresentation: RecallMapPresentation

    init() {
        let views = RecallTripViews()
        recallTripViews = views
        recallOverviewPresentation = RecallMapPresentation(preferenceKey: "recall.overview.map", memory: views, overview: true)
        recallDayPresentation = RecallMapPresentation(preferenceKey: "recall.day.map", memory: views)
        appleRecallDirections.onSavingChanged = { [weak self] saving in self?.ownerWork.set(.directionsSave, active: saving) }
        hopModeSaves.ownerWork = ownerWork
        backgroundMatching.ownerWork = ownerWork
        itinerary.resolveHop = { [weak self] row in RecallSelectedHop(row: row, requests: self?.appleRecallDirections.plan?.requests ?? []) }
    }
    var bookEditorOpen = false
    var bookHasUnsavedEdits = false
    var bookIsSaving = false
    var bookCloseRequested = false
    var bookWantsToQuit = false
    var bookProtectionNotice = ""
    var showsError = false
    let rememberedRoadMaps = RememberedRoadMaps()
    private(set) var roadFileSelectionChange: UInt64 = 0
    var roadFileMapSelection: RoadFileMapSelection? { didSet { roadFileSelectionChange &+= 1 } }
    var photoRailMapSelection: PhotoRailMapSelection?
    var airportPhotoSelection: AirportPhotoMapSelection?
    var excursionMapSelection: (revision: UUID, analysis: UUID, row: ExcursionInterval)?
    @ObservationIgnored var session: LibrarySession? {
        didSet {
            rememberedRoadMaps.resetScope()
            areaNames.offline = [:]
            loadOfflinePlaceNames()
            photoRailMapSelection = nil; roadFileMapSelection = nil; excursionMapSelection = nil; airportPhotoSelection = nil
            appleRecallDirections.reset(); recallChronology = nil; recallChronologyKey = ""
            recallChronologyBuild?.task.cancel(); recallChronologyBuild = nil
            recallChronologyTripRevisionID = nil; recallChronologyAnalysisID = nil; recallChronologyTrip = nil; recallChronologyWasHistorical = false; recallChronologyError = ""
            recallAirportChapters = [:]; recallLocatedAirports = [:]; recallAirLegs = []; recallAirportClockComparisons = []; recallAirClockConflicts = []; recallAirLegError = ""
            if session != nil { watchMemoryPressure() }
        }
    }
    @ObservationIgnored lazy var photoWatching = PhotoWatchCoordinator(store: self)
    @ObservationIgnored lazy var semanticSearch = PhotoSemanticSearchController(store: self)
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private let images = NSCache<NSUUID, NSImage>()
    /// Written whenever a library opens; its presence also tells a Mac that has used Journey before.
    static let bookmarkKey = "lastLibraryBookmark"
    /// False in a launch that names a stand-in road pack or place pack on this Mac
    /// (`HostedRoadPackHost.StandIn`): what is taken from it is kept in whichever library is open, so
    /// that launch does not reopen the last library by itself, and the library it opens is not the one
    /// the next launch reopens.
    static let remembersLibrary = HostedRoadPackHost.launchStandIn == nil && HostedPlacePackHost.launchStandIn == nil

    var photos: [PhotoRecord] { snapshot?.photos ?? [] }
    var selectedPhoto: PhotoRecord? { photo(selectedPhotoID) }
    var days: [PhotoDay] { grouped(photos) }
    var relationships: PhotoRelationships { snapshot?.relationships ?? PhotoRelationships(photos: []) }
    var filteredPhotos: [PhotoRecord] {
        // Every photo is tested by itself against values read here once: runs of the library side by side,
        // each with its own memo of camera models (a model often repeats across a folder), and the sort
        // keys read with them. The result is sorted afterwards (`browsingOrder`), so the runs' order changes nothing.
        let scope = photoScope, search = search, subjects = photoSubjects, display = photoCaptureDisplayIndex
        let contentIndex = photoContentIndex
        let semanticMatches = semanticSearch.activeResult?.matches ?? [:]
        let photos = photos
        let part = max(2_048, photos.count / (RoutingTuning.workers * 4) + 1)
        let parts = stride(from: 0, to: photos.count, by: part).map { $0..<min($0 + part, photos.count) }
        let kept = ParallelWork.mapInOrder(parts) { range -> [(key: String, photo: PhotoRecord)] in
            var cameraMatches: [String: Bool] = [:]
            return photos[range].compactMap { photo in
                func shown() -> Bool {
                    guard scope.contains(photo) else { return false }
                    if search.isEmpty || photo.relativePath.localizedStandardContains(search) { return true }
                    if subjects[photo.id]?.contains(where: { $0.name.localizedStandardContains(search) }) == true { return true }
                    if let camera = photo.metadata.camera {
                        let matches: Bool
                        if let saved = cameraMatches[camera] { matches = saved }
                        else { matches = camera.localizedStandardContains(search); cameraMatches[camera] = matches }
                        if matches { return true }
                    }
                    return semanticMatches[photo.id] != nil || (contentIndex.count > 0 && contentIndex.matches(photoID: photo.id, query: search))
                }
                return shown() ? (display.value(for: photo.id)?.sortKey ?? "9999", photo) : nil
            }
        }.flatMap { $0 }
        return Self.browsingOrder(kept)
    }
    /// `kept` sorted by capture key, then path, as one stable sort of it gives: runs of it are sorted side
    /// by side, then neighbouring runs merged side by side, a level at a time, the earlier run first on a
    /// tie. Fewer than two runs' worth (and `width` 1) sorts here in one go.
    nonisolated static func browsingOrder(_ kept: [(key: String, photo: PhotoRecord)], width: Int = RoutingTuning.workers,
                                          minimum: Int = 2_048) -> [PhotoRecord] {
        func before(_ a: (key: String, photo: PhotoRecord), _ b: (key: String, photo: PhotoRecord)) -> Bool {
            (a.key, a.photo.relativePath) < (b.key, b.photo.relativePath)
        }
        let part = max(minimum, kept.count / (max(1, width) * 4) + 1)
        guard width > 1, kept.count > part else { return kept.sorted(by: before).map(\.photo) }
        var runs = ParallelWork.mapInOrder(stride(from: 0, to: kept.count, by: part).map { $0..<min($0 + part, kept.count) }, width: width) {
            kept[$0].sorted(by: before)
        }
        while runs.count > 1 {
            let level = runs
            runs = ParallelWork.mapInOrder(Array(stride(from: 0, to: level.count, by: 2)), width: width) { first in
                guard first + 1 < level.count else { return level[first] }
                let left = level[first], right = level[first + 1]
                var merged: [(key: String, photo: PhotoRecord)] = []
                merged.reserveCapacity(left.count + right.count)
                var l = 0, r = 0
                while l < left.count, r < right.count {
                    if before(right[r], left[l]) { merged.append(right[r]); r += 1 } else { merged.append(left[l]); l += 1 }
                }
                merged += left[l...]; merged += right[r...]
                return merged
            }
        }
        return runs[0].map(\.photo)
    }
    var visiblePhotos: [PhotoRecord] { shown(filteredPhotos) }
    /// The photos `photos` shows: with RAW+JPEG as one, a pair counts once unless its two files differ in time.
    private func shown(_ photos: [PhotoRecord]) -> [PhotoRecord] {
        guard groupsRAWCompanions else { return photos }
        // Read once, not once per photo: each read of `relationships` copies the library snapshot.
        let relationships = self.relationships, index = photoCaptureDisplayIndex
        let visibleIDs = Set(photos.map(\.id))
        return photos.filter { photo in
            let representative = relationships.representativeID(for: photo.id)
            if representative == photo.id || !visibleIDs.contains(representative) { return true }
            return index.hasDifferentTimeOrBasis(photo.id, representative)
        }
    }
    /// The trip that holds a photo (the first listed, as the sidebar orders them), for 모든 사진's
    /// 이 여행에서 보기. Built once per set of trip revisions, not per photo tile.
    func tripID(containing photoID: UUID) -> UUID? {
        let trips = self.trips
        let revisions = trips.map(\.id)
        if photoTripIndex.revisions != revisions {
            var index: [UUID: UUID] = [:]
            for revision in trips { for id in revision.trip.photoIDs where index[id] == nil { index[id] = revision.trip.id } }
            photoTripIndex = (revisions, index)
        }
        return photoTripIndex.trips[photoID]
    }
    @ObservationIgnored private var photoTripIndex: (revisions: [UUID], trips: [UUID: UUID]) = ([], [:])
    /// 모든 사진 as its header counts it with no search or dates chosen, for the sidebar's badge.
    /// Worked out once per snapshot and setting: the sidebar asks on every redraw, scrolling and map drags included.
    var libraryPhotoCount: Int {
        access(keyPath: \.snapshot)
        let key = (snapshotGeneration, groupsRAWCompanions)
        if let counted = libraryPhotoCountCache, counted.key == key { return counted.count }
        let count = shown(photos).count
        libraryPhotoCountCache = (key, count)
        return count
    }
    @ObservationIgnored private var libraryPhotoCountCache: (key: (UInt64, Bool), count: Int)?
    var browseSummary: (line: String, help: String) {
        let filtered = filteredPhotos
        return ArchiveText.browseSummary(photos: shown(filtered).count, files: filtered.count)
    }
    var visibleDays: [PhotoDay] { grouped(visiblePhotos) }
    var title: String {
        if !search.isEmpty { return String(localized: "검색 결과") }
        if let navigation, navigation.hasPrefix("day:") { return ArchiveDate.title(String(navigation.dropFirst(4))) }
        if let navigation, navigation.hasPrefix("source:"), let source = snapshot?.sources.first(where: { "source:" + $0.id.uuidString == navigation }) { return source.record.name }
        if importSelection != nil { return String(localized: "이번에 추가한 사진") }
        return String(localized: "모든 사진")
    }

    func createLibrary() {
        guard !isBusy, !savingJournalFirst(then: { [weak self] in self?.createLibrary() }), !protectLibraryEdits() else { return }
        photoWatching.pauseCurrentWork()
        let panel = NSSavePanel()
        panel.title = String(localized: "Trailback 보관함 만들기")
        panel.nameFieldStringValue = "Travel Archive.\(AppIdentity.libraryExtension)"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(exportedAs: "com.trailback.library", conformingTo: .package)]
        panel.message = String(localized: "사진 정보와 미리보기를 보관할 위치를 고르세요. 사진 원본은 기존 폴더에 유지됩니다.")
        let previousSession = session
        Task {
            guard let url = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: previousSession) else { return }
            perform(activity: String(localized: "보관함 만드는 중…"), blocksWindow: true, failure: String(localized: "보관함을 만들지 못했습니다")) {
                let library = try await Task.detached { try LibrarySession.create(at: url, title: url.deletingPathExtension().lastPathComponent) }.value
                try await self.attach(library)
            }
        }
    }

    func openLibrary() {
        guard !isBusy, !FilePanel.isPresenting, !savingJournalFirst(then: { [weak self] in self?.openLibrary() }), !protectLibraryEdits() else { return }
        let previousSession = session
        let panel = NSOpenPanel()
        panel.title = String(localized: "Trailback 보관함 열기")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.treatsFilePackagesAsDirectories = true
        panel.allowedContentTypes = []
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Trailback 보관함 패키지 또는 보관함 폴더를 선택하세요.")
        Task {
            guard let url = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: previousSession) else { return }
            open(url)
        }
    }

    /// `restoring`: the library opened last, opened at launch. Its failure goes to the status line, not an alert.
    func open(_ url: URL, restoring: Bool = false) {
        // Asking for the library that is already open, or already on its way, is not an error.
        let target = url.standardizedFileURL
        guard session?.url.standardizedFileURL != target, openingLibraryURL != target else { return }
        guard !savingJournalFirst(then: { [weak self] in self?.open(url, restoring: restoring) }), !protectLibraryEdits() else { return }
        // While another task runs, `perform` would drop this request; marking the library as
        // opening then would make every later request for it look like a duplicate.
        guard !isBusy else {
            status = String(localized: "다른 작업이 끝난 뒤 보관함을 다시 여세요.")
            return
        }
        openingLibraryURL = target
        // With no library on screen the window itself shows the one being opened.
        perform(activity: String(localized: "보관함 여는 중…"), blocksWindow: snapshot != nil, failure: String(localized: "보관함을 열지 못했습니다")) {
            defer { self.openingLibraryURL = nil }
            do {
                // The library's first read goes on while its integrity check runs; both end before it shows.
                let opened = try await Task.detached { try await LibrarySession.openWithSnapshot(at: url) }.value
                try await self.attach(opened.session, read: opened.snapshot)
            } catch where restoring && !(error is CancellationError) {
                self.status = String(localized: "지난번에 연 보관함을 열지 못했습니다") + " · " + OwnerErrorText(error).message
            }
        }
    }

    /// Opens the library opened last. One that is gone, or is no library any more, is forgotten without an
    /// alert: the start screen shows, and the status line says why. One that cannot be read now (its drive is
    /// not plugged in, or the app may not read its folder yet) is kept for a later launch.
    func restoreLastLibrary(defaults: UserDefaults = .standard) {
        defer { awaitsLastLibrary = false }
        guard Self.remembersLibrary, session == nil, let data = defaults.data(forKey: Self.bookmarkKey) else { return }
        switch Self.rememberedLibrary(data) {
        case .library(let url):
            open(url, restoring: true)
        case .unreadable:
            status = Self.isOnAbsentVolume(data) ? String(localized: "지난번에 연 보관함이 있는 드라이브가 연결되어 있지 않습니다")
                : String(localized: "지난번에 연 보관함을 지금은 읽을 수 없어 시작 화면을 엽니다")
        case .gone:
            // A library on a drive not plugged in now is kept for a launch with the drive.
            if Self.isOnAbsentVolume(data) { status = String(localized: "지난번에 연 보관함이 있는 드라이브가 연결되어 있지 않습니다"); return }
            defaults.removeObject(forKey: Self.bookmarkKey)
            status = String(localized: "지난번에 연 보관함을 찾지 못해 시작 화면을 엽니다")
        }
    }
    enum RememberedLibrary: Equatable { case library(URL), gone, unreadable }
    /// What the bookmark of the library opened last points at now. `gone` only where the bookmark is
    /// unusable or a library's file is definitely not there; a refused or failed read is `unreadable`.
    nonisolated static func rememberedLibrary(_ bookmark: Data) -> RememberedLibrary {
        let url: URL
        do { url = try LibraryBookmark.resolve(bookmark) } catch {
            let error = error as NSError
            let missing = error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError, NSFileReadCorruptFileError].contains(error.code)
            return missing ? .gone : .unreadable
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        for name in ["Library.json", "Archive.sqlite"] {
            var info = stat()
            guard stat(url.appendingPathComponent(name).path, &info) == 0 else {
                return errno == ENOENT || errno == ENOTDIR ? .gone : .unreadable
            }
        }
        return .library(url)
    }
    /// Whether the bookmark's folder is on a drive under /Volumes that is not mounted now.
    nonisolated static func isOnAbsentVolume(_ bookmark: Data) -> Bool {
        guard let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path else { return false }
        let parts = URL(fileURLWithPath: path).pathComponents
        return parts.count > 2 && parts[1] == "Volumes" && !FileManager.default.fileExists(atPath: "/Volumes/" + parts[2])
    }

    func referencePhotos() {
        guard !isBusy, let session else { return }
        photoWatching.pauseCurrentWork()
        let panel = NSOpenPanel()
        panel.title = String(localized: "사진 폴더 추가")
        panel.message = String(localized: "사진 폴더를 선택하세요. 원본은 그대로 읽고 작은 미리보기만 보관합니다. 내보내기가 끝난 뒤 새 사진을 가져올 수 있습니다.")
        panel.prompt = String(localized: "폴더 추가")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        Task {
            guard let folder = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            // The trips stay readable while photos come in: the task shows on the status line with 멈추기.
            perform(activity: String(localized: "사진을 가져오는 중…"), cancellable: true, blocksWindow: false, copying: .importing) {
                let report = try await session.reference(folder: folder) { update in
                    await self.updateProgress(update)
                }
                try await self.finishImport(report)
            }
        }
    }

    func rescan(_ source: SourceStatus) {
        guard let session else { return }
        perform(activity: String(localized: "새 사진을 가져오는 중…"), cancellable: true, blocksWindow: false, copying: .rescanning) {
            let report = try await session.rescan(sourceID: source.id) { update in
                await self.updateProgress(update)
            }
            try await self.finishImport(report)
        }
    }

    func relink(_ source: SourceStatus) {
        guard let session, !isBusy else { return }
        photoWatching.pauseCurrentWork()
        let panel = NSOpenPanel()
        panel.title = String(localized: "사진 폴더 다시 연결")
        panel.message = String(localized: "원본 사진이 있는 새 위치를 고르세요. 저장된 해시로 같은 파일인지 확인하며, 찾지 못한 사진도 보관함에서 지우지 않습니다.")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        Task {
            guard let folder = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            perform(activity: String(localized: "원본 파일을 확인하는 중…"), blocksWindow: true, failure: String(localized: "사진 폴더를 다시 연결하지 못했습니다")) {
                let count = try await session.relink(sourceID: source.id, to: folder)
                try await self.reloadSnapshot(session)
                self.status = String(localized: "사진 폴더를 다시 연결했습니다 · 저장된 파일 \(String(describing: count))개 일치")
            }
        }
    }

    /// Asks before deleting a trip or taking a folder out of the library; the window shows the question.
    func requestRemoval(_ removal: LibraryRemoval) {
        guard !isBusy else { status = Self.busyRetryStatus; return }
        guard !hasUnsavedEdits else { status = String(localized: "저장하지 않은 편집을 저장하거나 닫은 뒤 다시 시도하세요"); return }
        pendingRemoval = removal
    }

    /// The question for `pendingRemoval`, in what it changes for the owner.
    var removalConfirmation: RemovalConfirmation? {
        switch pendingRemoval {
        case .trip(let id):
            guard let trip = trips.first(where: { $0.trip.id == id })?.trip else { return nil }
            return RemovalConfirmation(title: String(localized: "‘\(String(describing: trip.title))’ 여행을 삭제할까요?"),
                message: String(localized: "여행 목록에서 사라지고, 이 여행의 지도와 하루 기록도 더 이상 보이지 않습니다. ")
                    + String(localized: "사진 \(String(describing: TripStatistics.grouped(trip.photoIDs.count)))장은 보관함에 그대로 남고, 사진 원본도 바뀌지 않습니다. ")
                    + String(localized: "삭제하기 전에 보관함 사본을 만들어 14일 동안 보관합니다."),
                action: String(localized: "여행 삭제"))
        case .folder(let id):
            guard let source = snapshot?.sources.first(where: { $0.id == id }) else { return nil }
            let leaving = Set(photos.filter { $0.sourceID == id }.map(\.id))
            let tripCount = trips.filter { !leaving.isDisjoint(with: $0.trip.photoIDs) }.count
            let leavingCount = TripStatistics.grouped(leaving.count)
            var message = (tripCount > 0
                ? String(localized: "이 폴더의 사진 \(String(describing: leavingCount))장이 보관함과 여행 \(String(describing: tripCount))개, 그 하루 기록에서 빠지고 보관함에 저장된 미리보기도 지워집니다. ")
                : String(localized: "이 폴더의 사진 \(String(describing: leavingCount))장이 보관함에서 빠지고 보관함에 저장된 미리보기도 지워집니다. "))
                + (tripCount > 0 ? String(localized: "하루 기록의 글과 폴더 안의 사진 원본은 그대로 남습니다. ") : String(localized: "폴더 안의 사진 원본은 그대로 남습니다. "))
                // Photo ids are not kept: a folder added again comes in as new photos.
                + String(localized: "폴더를 다시 추가하면 사진은 새 사진으로 들어오고, 여행·하루 기록과 사진 시간·위치 보정은 돌아오지 않습니다. ")
            if photoWatching.status(id).phase != .off { message += String(localized: "새 사진 자동 추가도 꺼집니다. ") }
            message += String(localized: "빼기 전에 보관함 사본을 만들어 14일 동안 보관합니다.")
            return RemovalConfirmation(title: String(localized: "‘\(String(describing: source.record.name))’ 폴더를 보관함에서 뺄까요?"),
                message: message, action: String(localized: "보관함에서 빼기"))
        case nil: return nil
        }
    }

    func confirmRemoval(_ removal: LibraryRemoval) {
        pendingRemoval = nil
        guard !hasUnsavedEdits else { status = String(localized: "저장하지 않은 편집을 저장하거나 닫은 뒤 다시 시도하세요"); return }
        switch removal {
        case .trip(let id): deleteTrip(id)
        case .folder(let id): removeFolder(id)
        }
    }

    /// The trip leaves the list; its photos stay in the library. The screen moves to the next trip in
    /// the sidebar's order, or to the photo library when it was the last one.
    private func deleteTrip(_ id: UUID) {
        guard let session, let trip = trips.first(where: { $0.trip.id == id })?.trip else { return }
        let order = trips.sorted { $0.trip.start > $1.trip.start }.map(\.trip.id)
        perform(activity: String(localized: "여행을 삭제하는 중…"), blocksWindow: true, failure: String(localized: "여행을 삭제하지 못했습니다")) {
            try await session.deleteTrip(tripID: id)
            let wasOpen = self.selectedTripID == id || self.tripWorkspace?.revision.trip.id == id
            // Only the trip screen moves; deleting the remembered trip from 모든 사진 or a folder stays there.
            let onTripScreen = self.navigation == "trips"
            if wasOpen { self.resetTripSelection() }
            try await self.reloadSnapshot(session)
            if wasOpen {
                let remaining = order.filter { tripID in tripID != id && self.trips.contains { $0.trip.id == tripID } }
                let position = order.firstIndex(of: id) ?? 0
                if let next = remaining.indices.contains(position) ? remaining[position] : remaining.last {
                    self.selectedTripID = next
                    if onTripScreen { self.navigation = "trips" }
                } else if onTripScreen { self.navigation = "all" }
            }
            self.status = String(localized: "‘\(String(describing: trip.title))’ 여행을 삭제했습니다 · 사진은 보관함에 남아 있고, 삭제 전 보관함 사본은 14일 동안 보관합니다")
        }
    }

    /// The folder's photos leave the library, its trips and day records; the original files stay where they are.
    private func removeFolder(_ id: UUID) {
        guard let session, let source = snapshot?.sources.first(where: { $0.id == id }) else { return }
        let leaving = Set(photos.filter { $0.sourceID == id }.map(\.id))
        perform(activity: String(localized: "사진 폴더를 보관함에서 빼는 중…"), blocksWindow: true, failure: String(localized: "사진 폴더를 빼지 못했습니다")) {
            let result = try await session.removeSource(sourceID: id)
            self.photoWatching.disable(id)
            if self.navigation == "source:" + id.uuidString { self.navigation = "all" }
            if let selected = self.selectedPhotoID, leaving.contains(selected) { self.selectedPhotoID = nil }
            if let preview = self.photoPreviewPhoto, leaving.contains(preview.id) { self.photoPreviewPhoto = nil }
            self.importSelection = self.importSelection?.subtracting(leaving)
            try await self.reloadSnapshot(session)
            self.images.removeAllObjects()
            self.previewRevision += 1
            if !result.journalRemovals.isEmpty { try await self.journalRecordsChanged(result.journalRemovals, removing: leaving, adding: []) }
            if let open = self.selectedTripID, result.changedTripIDs.contains(open) {
                try await self.refreshTripWorkspaceIfLoaded()
                // The trip's route is worked out again without the photos, once this ends.
                self.analyzeTripAfterCurrentWork(tripID: open)
            }
            self.status = String(localized: "‘\(String(describing: source.record.name))’ 폴더를 보관함에서 뺐습니다 · 사진 \(String(describing: TripStatistics.grouped(result.removedPhotoCount)))장. ")
                + String(localized: "원본 파일은 그대로이고, 빼기 전 보관함 사본은 14일 동안 보관합니다")
        }
    }

    func browseImported(_ report: ImportReport) {
        guard !report.addedPhotoIDs.isEmpty else { return }
        navigation = "all"
        calendarDayKey = nil
        photoDateMode = .all
        search = ""
        selectedPhotoID = nil
        importSelection = Set(report.addedPhotoIDs)
        showsReport = false
    }

    func clearImportSelection() {
        importSelection = nil
    }

    func selectRelated(_ id: UUID) {
        clearImportSelection()
        groupsRAWCompanions = false
        search = ""
        calendarDayKey = nil
        photoDateMode = .all
        navigation = "all"
        selectedPhotoID = id
    }

    func refresh() {
        guard let session, !isBusy else { return }
        perform(activity: String(localized: "폴더 연결 상태 확인 중…"), blocksWindow: true, failure: String(localized: "폴더 상태를 새로고침하지 못했습니다")) { try await self.reloadSnapshot(session); self.status = String(localized: "폴더 연결 상태를 새로고침했습니다") }
    }

    /// Coming back to the app: are the photo folders still connected? Nothing is locked, paused or
    /// announced, and the library is not read again; ⌘R remains the full check.
    func checkFolderConnections() {
        guard let session, let snapshot, !isBusy, connectionCheck == nil else { return }
        let generation = snapshotGeneration, read = installedRead
        connectionCheck = Task {
            defer { connectionCheck = nil }
            guard let updated = try? await session.refreshingConnections(of: snapshot),
                  self.session === session, snapshotGeneration == generation, !isBusy else { return }
            // The same snapshot with its folders' state: it keeps the place of the one it was made from.
            let prepared = await prepare(updated, read: read, session: session)
            guard snapshotGeneration == generation, !isBusy else { return }
            install(prepared)
        }
    }

    func backup() {
        guard let session, !isBusy else { return }
        photoWatching.pauseCurrentWork()
        let panel = NSSavePanel()
        panel.title = String(localized: "보관함 백업")
        panel.nameFieldStringValue = String(localized: "\(String(describing: session.manifest.title)) 백업") + ".\(AppIdentity.libraryExtension)"
        panel.allowedContentTypes = [UTType(exportedAs: "com.trailback.library", conformingTo: .package)]
        panel.message = String(localized: "사진 정보와 미리보기를 백업합니다. 외부 폴더의 원본 사진은 별도로 백업해야 합니다.")
        Task {
            guard let destination = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            perform(activity: String(localized: "보관함 백업 중…"), cancellable: true, blocksWindow: false, copying: .backup) { try await session.backup(to: destination); self.status = String(localized: "보관함 백업을 만들었습니다: \(String(describing: destination.lastPathComponent))") }
        }
    }

    func closeLibrary() {
        guard !isBusy, !savingJournalFirst(then: { [weak self] in self?.closeLibrary() }), !protectLibraryEdits() else { return }
        photoWatching.bind(nil)
        session = nil
        snapshot = nil
        libraryURL = nil
        calendarDayKey = nil
        photoDateMode = .all
        selectedPhotoID = nil
        navigation = "all"
        search = ""
        status = ""
        importReport = nil
        importSelection = nil
        selectedEvidenceID = self.snapshot?.temporal.sources.first?.id
        selectedObservationID = nil
        proposedGeotag = nil
        clockRestoresWaiting = []
        inPlaceEdits.clear()
        mapPlacing.end()
        resetTripSelection()
        resetRouting()
        resetFlight()
        resetAI()
        resetJournal()
        resetPlanner()
        images.removeAllObjects()
        previewRevision += 1
    }

    func cancel() { operation?.cancel() }

    func thumbnail(_ photo: PhotoRecord) async -> NSImage? {
        if let cached = images.object(forKey: photo.id as NSUUID) { return cached }
        guard let session else { return nil }
        let id = photo.id
        // Read and decoded off the main thread and off the library actor, as many at once as the views
        // ask for: a preview should appear at once, and drawing it should not decode it on the main thread.
        let decoded = await Task.detached(priority: .userInitiated) { () -> DecodedImage? in
            guard let data = session.thumbnailData(for: id), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(DecodedImage.init)
        }.value
        guard let decoded else { return nil }
        let image = NSImage(cgImage: decoded.image, size: .zero)
        images.setObject(image, forKey: photo.id as NSUUID, cost: Int(image.size.width * image.size.height * 4))
        return image
    }

    /// Showing a file in Finder is not a task of the library: it neither waits for one nor locks the window.
    func reveal(_ photo: PhotoRecord) {
        guard let session else { return }
        Task {
            do { NSWorkspace.shared.activateFileViewerSelecting([try await session.originalURL(for: photo.id)]) }
            catch { present(error) }
        }
    }

    func source(for photo: PhotoRecord) -> SourceStatus? { snapshot?.sources.first { $0.id == photo.sourceID } }
    func path(for photo: PhotoRecord) -> String {
        URL(fileURLWithPath: source(for: photo)?.resolvedPath ?? "").appendingPathComponent(photo.relativePath).path
    }
    func moveSelection(_ direction: Int) {
        let visible = visiblePhotos
        guard !visible.isEmpty else { return }
        let index = selectedPhotoID.flatMap { id in visible.firstIndex { $0.id == id } } ?? (direction > 0 ? -1 : visible.count)
        selectedPhotoID = visible[min(max(index + direction, 0), visible.count - 1)].id
    }
    func clearHiddenSelection() {
        // Non-photo workspaces use this selection as their source context.
        // A semantic-only hit need not satisfy the literal browser query there.
        guard photoSemanticKey != nil || [nil, "all"].contains(navigation) || navigation?.hasPrefix("source:") == true || navigation?.hasPrefix("day:") == true else { return }
        if !visiblePhotos.contains(where: { $0.id == selectedPhotoID }) { selectedPhotoID = nil }
    }

    private func grouped(_ photos: [PhotoRecord]) -> [PhotoDay] {
        Dictionary(grouping: photos, by: { photoCaptureDisplayIndex.value(for:$0.id)?.dayKey ?? "undated" }).map { PhotoDay(id: $0.key, photos: $0.value) }.sorted { $0.id < $1.id }
    }
    /// `read`: the library's snapshot already read as it opened (`LibrarySession.openWithSnapshot`), which
    /// reads nothing the settings below change; read here otherwise.
    private func attach(_ library: LibrarySession, read: LibrarySnapshot? = nil) async throws {
        // The coverage and route inspectors can open before either map pane.
        // All entry points should see the same verified public map extents.
        if let caches = AppIdentity.cachesFolder {
            await library.useRoadCoverageCache(at: caches.appendingPathComponent("Routing", isDirectory: true))
        }
        // Photos without a recorded offset take the zone of where they were taken from the zone boundaries, read when first needed.
        // When the boundaries cannot be read the lookup says so, and the library falls back to the nearest city.
        await library.usePlaceTimeZones { coordinate in try? WorldTimeZoneResource.index.get().timeZoneIDs(at: coordinate) }
        // Short flights between two airports, and the airport a flight leaves from, are told by the bundled catalog.
        await library.useAirports { try? AirportResource.catalog.get() }
        let prepared: PreparedSnapshot
        if let read {
            snapshotReads &+= 1
            prepared = await prepare(read, read: snapshotReads, session: library)
        } else {
            prepared = try await prepareSnapshot(library)
        }
        let snapshot = prepared.snapshot
        self.session = library
        // The library just opened is what shows, whatever was shown meanwhile.
        if !install(prepared) { self.snapshot = snapshot }
        libraryURL = library.url
        calendarDayKey = nil
        photoDateMode = .all
        selectedPhotoID = nil
        search = ""
        importReport = nil
        importSelection = nil
        selectedEvidenceID = self.snapshot?.temporal.sources.first?.id
        selectedObservationID = nil
        proposedGeotag = nil
        clockRestoresWaiting = []
        inPlaceEdits.clear()
        mapPlacing.end()
        resetTripSelection()
        resetRouting()
        resetFlight()
        resetAI()
        resetJournal()
        resetPlanner()
        // Straight to the trip that was open last time, or the latest one; the photo library only
        // when there is no trip yet. The trip screen remembers its own day.
        let remembered = Self.lastTrip(of: library.manifest.id)
        if let trip = trips.first(where: { $0.trip.id == remembered }) ?? trips.max(by: { $0.trip.start < $1.trip.start }) {
            selectedTripID = trip.trip.id
            navigation = "trips"
        } else {
            navigation = "all"
        }
        status = library.migrationBackupURL.map { String(localized: "보관함 형식을 갱신했습니다 · 이전 데이터베이스 백업: \(String(describing: $0.path))") } ?? ""
        if snapshot.unreadableRecordCount > 0 {
            status = (status.isEmpty ? "" : status + " · ") + String(localized: "읽지 못한 기록 \(String(describing: snapshot.unreadableRecordCount))개를 건너뛰고 보관함을 열었습니다")
        }
        // Behind a fresh copy of the database, road areas that can be fetched again leave it and old route
        // calculations beyond the newest two of each trip go; the owner's records all stay. The app keeps no
        // copies of the library, so this waits for one made otherwise.
        Task { _ = try? await library.compactStorageIfNeeded() }
        // Once for a library made before it: the index that lets a trip open without reading every trip's roads.
        Task { try? await library.addRoadProposalTripIndexIfMissing() }
        images.removeAllObjects()
        previewRevision += 1
        images.totalCostLimit = 64 * 1024 * 1024
        if Self.remembersLibrary {
            do { UserDefaults.standard.set(try LibraryBookmark.create(for: library.url), forKey: Self.bookmarkKey) }
            catch { reportOnStatusLine("보관함을 열었습니다. 다음 실행 때 자동으로 다시 열 수는 없습니다", error) }
        }
        photoWatching.bind(library)
    }
    private func finishImport(_ report: ImportReport) async throws {
        importReport = report
        if let session { try await joinArrivedPhotosToOpenTrip(Set(report.addedPhotoIDs), library: session) }
        if let session { try await reloadSnapshot(session) } else { snapshot = nil }
        images.removeAllObjects()
        previewRevision += 1
        status = ArchiveText.importSummary(report)
        if !report.issues.isEmpty { showsReport = true }
        // The first photos of a library with no trip go straight to a new trip over the period they span.
        else if report.imported > 0, trips.isEmpty, !photos.isEmpty { editTrip(around: unassignedImportedPhoto(report)) }
    }
    private func updateProgress(_ update: PhotoImportProgress) {
        switch update {
        case .discovering(let files, let photos):
            progressIsDeterminate = false
            progress = 0
            activity = String(localized: "폴더 확인 중 · 파일 \(String(describing: files))개 · 사진 후보 \(String(describing: photos))개")
        case .reading(let completed, let total):
            progressIsDeterminate = true
            progress = total > 0 ? Double(completed) / Double(total) : 1
            activity = String(localized: "사진 읽는 중 · \(String(describing: total))개 중 \(String(describing: completed))개")
        }
    }
    /// Runs one task of the library at a time. Only long work locks the window (`blocksWindow`, by
    /// default whatever can be stopped); anything else leaves it usable, and work that ends within
    /// a moment shows nothing at all. `failure` names what could not be done, for the alert's title and
    /// the status line; work that copies files (`copying`) names its own and asks before Journey quits.
    func perform(activity: String = String(localized: "처리 중…"), cancellable: Bool = false, blocksWindow: Bool? = nil, sparesJournals: Bool = false,
                 copying: CopyingWork? = nil, failure: String? = nil,
                 _ action: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else {
            status = Self.busyRetryStatus
            return
        }
        let display: BusyDisplay = blocksWindow ?? cancellable ? .window : .statusLine
        isBusy = true
        busyWorkSparesJournals = sparesJournals
        canCancel = cancellable
        copyingWork = copying
        let failureTitle = failure ?? copying?.failureTitle ?? Self.genericFailureTitle
        self.activity = activity
        progress = 0
        progressIsDeterminate = false
        operation = Task {
            let reveal = Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                // An earlier failure left on the status line would hide this work's progress and 멈추기.
                if display == .statusLine { dismissStatusFailure() }
                busyDisplay = display
            }
            defer {
                // The task line's route run ends with its task, so a late count is dropped and the trip's
                // notice stops saying a route is being found.
                taskRouteRun = nil
                reveal.cancel(); busyDisplay = .hidden; isBusy = false; busyWorkSparesJournals = false; canCancel = false; copyingWork = nil; operation = nil
                // A trip chosen while this ran could not open yet.
                if tripScreenAwaitsItsTrip { loadTripWorkspace() }
                // The window was closed while this ran and the owner chose to let it finish first.
                if quitsWhenCopyEnds { quitsWhenCopyEnds = false; NSApp.terminate(nil) }
            }
            do { await photoWatching.pauseAndWait(); try Task.checkCancellation(); try await action() }
            catch is CancellationError {
                if let session { _ = try? await reloadSnapshot(session) } else { snapshot = nil }
                status = String(localized: "작업을 취소했습니다. 이미 저장된 기록은 유지됩니다.")
            }
            catch { present(error, title: failureTitle) }
        }
    }
    /// Stops the running task and waits until it has cleaned up after itself, such as a backup's half-made copy.
    func cancelAndWait() async {
        let running = operation
        running?.cancel()
        await running?.value
    }
    private func scheduleStatusClear() {
        statusClear?.cancel()
        guard !status.isEmpty else { statusClear = nil; return }
        let shown = status
        statusClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !Task.isCancelled, self.status == shown, self.currentStatusFailure == nil else { return }
            // A day record still opening keeps saying so; it clears the line itself once it opens.
            if self.journalOpening, shown == Self.journalOpeningStatus { return }
            self.status = ""
        }
    }
    static var journalOpeningStatus: String { String(localized: "하루 기록을 여는 중…") }
    nonisolated static let genericFailureTitle = String(localized: "작업을 완료하지 못했습니다")
    private func present(_ error: Error, title: String = ArchiveStore.genericFailureTitle) {
        let text = OwnerErrorText(error)
        errorTitle = title; errorMessage = text.alertText; errorTechnical = text.technical ?? ""; errorRecovery = text.recovery
        status = "\(title) · \(text.message)"
        statusFailure = StatusFailure(status: status, text: text, title: title)
        showsError = true
    }
}

struct MapSpanFocus: Equatable {
    let start: Date
    let end: Date
    let highlight: Bool
    let token: UUID
}

/// A rail candidate shown on the trip map; nothing in 1.0 sets it any more.
struct PhotoRailMapSelection {
    let revision, analysis: UUID
    let candidate: PhotoRailWindow.Candidate
    let source: String
    var geometry: [GeoCoordinate] { candidate.legs.flatMap { $0.geometry ?? [] } }
    var access: [RailAccessRoad] = []
    var fitCoordinates: [GeoCoordinate] { geometry + access.flatMap { $0.path.geometry } }
}

/// Airport photos shown on the trip map; nothing in 1.0 sets it any more.
struct AirportPhotoMapSelection {
    let request = UUID()
    let revision: UUID
    let analysis: UUID
    let title: String
    let samples: [AirportCameraPassage.Sample]
    let photoIDs: Set<UUID>
    let area: AirportUnlocatedPhoto?
}

/// The indexes the store keeps beside a library snapshot, with the arrays they were made from.
private struct SnapshotIndexes: Sendable {
    let photos: [PhotoRecord]
    let clockRevisions: [ClockRevision]
    let captureDisplay: PhotoCaptureDisplayIndex
    let photosByID: [UUID: PhotoRecord]
    init(_ snapshot: LibrarySnapshot?, reusing previous: PhotoCaptureDisplayIndex) {
        let photos = snapshot?.photos ?? []
        let clockRevisions = snapshot?.temporal.clockRevisions ?? []
        self.photos = photos
        self.clockRevisions = clockRevisions
        // The display index and the photos by id are made from the same arrays and nothing of each
        // other: both at once, each made whole as before, taken in order.
        let built = ParallelWork.mapInOrder([0, 1]) { part -> (display: PhotoCaptureDisplayIndex?, byID: [UUID: PhotoRecord]?) in
            if part == 0 { return (PhotoCaptureDisplayIndex(photos: photos, clockRevisions: clockRevisions, reusing: previous), nil) }
            return (nil, Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
        }
        captureDisplay = built[0].display!
        photosByID = built[1].byID!
    }
    /// Made from this very snapshot. The arrays kept here hold the snapshot's own storage alive, so
    /// storage at the same address is the same contents.
    func matches(_ snapshot: LibrarySnapshot?) -> Bool {
        Self.same(photos, snapshot?.photos ?? []) && Self.same(clockRevisions, snapshot?.temporal.clockRevisions ?? [])
    }
    private static func same<T>(_ first: [T], _ second: [T]) -> Bool {
        guard first.count == second.count else { return false }
        if first.isEmpty { return true }
        return first.withUnsafeBufferPointer { a in second.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
    }
}

/// A camera's clock the light of its photos doubts, as the itinerary's 제안 행.
struct ClockDoubtRow: Equatable, Identifiable {
    let tripID: UUID
    let camera: String
    let dayID: TripRecallDay.ID
    /// The camera's first photo of that day: where 시간 고치기 opens.
    let photoID: UUID
    let words: String
    var id: String { camera }
}
