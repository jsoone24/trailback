import Foundation
import JourneyCore
#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers
#endif

/// The headless core a separate screen talks to: one JSON-RPC request in, one answer out
/// (`handle(_:)`). It holds at most one open library, as the Mac app does.
///
/// Reading only so far. Photos stand where the Mac app stands them (`TripPhotoPlacements`) and the links
/// between them follow the same rules; the itinerary rows and the road lines the Mac app draws while a
/// trip is open are not here yet.
public actor TrailbackService {
    public static let methods = ["hello", "library.open", "library.close", "trips.list", "trip.open", "trip.map", "day.photos", "day.itinerary", "photo.preview", "photo.thumbs", "library.summary", "library.contentToken", "photos.days", "library.create", "trip.draft", "trip.periodPhotos", "trip.save", "trip.delete", "sources.add", "sources.rescan", "sources.remove", "job.cancel", "sources.removal", "trip.removal", "photo.info", "journal.insert", "journal.setText", "journal.move", "journal.remove", "map.photoGroups", "map.setBundleShape", "trip.analyze", "places.search", "settings.localAI", "settings.setLocalAI", "hop.setMode", "sources.relink", "photo.setTime", "photo.shiftTimes", "photo.setPlaces", "photo.restoreClock", "photo.restoreLocation", "photo.restoreGPS", "edit.undo", "route.draft", "route.leg", "route.save", "route.erase", "trip.removePhotos", "gap.photos", "trip.addPhotos", "itinerary.gaps", "itinerary.land", "hop.endTarget", "hop.endChange", "photo.moveToDay", "photo.returnToCaptureDay", "hop.revert", "maps.estimate", "maps.fetch", "files.panel", "evidence.import", "trip.export", "trip.import", "library.backup", "journal.runOptions", "journal.runRefusal", "journal.makeRun", "journal.mergeRun", "journal.unmakeRun", "journal.setCover", "edit.answer", "map.places", "day.modes", "day.setUnusedMode", "book.composition", "book.saveComposition", "book.render", "book.savePDF", "photo.subjects", "photo.recordSubject", "photo.removeSubject", "photo.subjectReview", "photo.timeZoneCandidates", "photo.setClockZone", "photo.clockZones", "sources.watch", "sources.watchStatus", "sources.watchReport", "signs.suggestions", "signs.read", "signs.accept", "signs.dismiss", "settings.maps", "settings.setMaps", "settings.deleteAutomaticAreas", "settings.clearRouteCache", "settings.models", "settings.setModel", "settings.rereadScenes", "hop.otherNames", "block.rename", "trip.setTray", "landmark.visits", "placeStop.save", "placeStop.remove", "landmark.answer", "move.join", "photo.hide", "photo.decideEstimate", "photo.choosePlacement", "photos.semanticPolicy", "photos.setSemanticPolicy", "photos.semanticSearch", "ai.state", "ai.models", "ai.setPolicy", "ai.readPhoto", "ai.correlate", "ai.run", "ai.cancelQueued", "ai.review", "ai.restoreReview", "ai.raw", "journal.realign", "journal.restorePoints", "journal.restore", "route.followMissing", "suggestions.list", "suggestion.accept", "suggestion.dismiss", "suggestions.acceptAll", "network.import", "network.prepareExtent", "scenes.status", "scenes.setIdle", "scenes.pause", "scenes.resume", "roadFile.datasets", "roadFile.choices", "roadFile.setChoices", "roadFile.legs", "journal.attach", "journal.attachment", "clock.doubts", "clock.answerDoubt", "air.stops", "journal.groups"]
    public static let coreVersion = "trailbackd 0.1"

    var session: LibrarySession?
    /// Whether the held integrity check of the open library has been scheduled to start (once per `library.open`).
    private var checkRelease = false
    /// Waits for the check behind opening, then gives a library without it the index its road areas are read by.
    private var roadAreaIndex: Task<Void, Never>?
    /// Ends once the check behind opening has, and what it held back is saved: until then a write holds every read of the library.
    func libraryChecked() async { await libraryCheck?.value }
    private var libraryCheck: Task<Void, Never>?
    /// Second passes of quick trip opens still drawing their lines: the held integrity check waits for them (they read the same file from a cold drive).
    private var refinesRunning = 0
    /// The second pass of the last quick trip open. Loading a trip stops it: what it would draw is not shown any more.
    private var refineTask: Task<Void, Never>?
    /// The number of the request being answered (the screen counts its requests up, a second window from 1,000,000,000).
    @TaskLocal private static var requestNumber: Int?
    /// Whether the request being answered only reads what the trip's screen shows.
    @TaskLocal private static var isScreenRead = false
    /// What a trip's screen asks for by itself. Asked for a trip the window has since left, these end instead of reading that trip again;
    /// everything else (edits, exports) still runs.
    private static let screenReads: Set<String> = ["trip.map", "day.photos", "day.itinerary", "day.modes", "map.places", "route.followMissing", "signs.suggestions",
                                                   "suggestions.list", "landmark.visits", "itinerary.gaps", "hop.otherNames", "air.stops", "clock.doubts", "journal.groups",
                                                   "roadFile.datasets", "roadFile.choices", "roadFile.legs"]
    /// The last quick trip open each window asked for, and its load while it is being read. Opening another trip in the window stops the
    /// load, so trips passed over quickly are not each read to the end first. Requests may be taken up out of order: their numbers decide.
    private struct QuickOpen { let number: Int, tripID: UUID; var load: Task<OpenTrip, any Error>? }
    private var quickOpens: [Int: QuickOpen] = [:]
    /// Notes a quick open; throws when its window has already asked for another trip after it.
    private func beginQuickOpen(_ tripID: UUID) throws {
        guard let number = Self.requestNumber else { return }
        let window = number / 1_000_000_000
        if let last = quickOpens[window], last.tripID != tripID || last.number < number {
            if last.number > number { throw CancellationError() }
            if last.tripID != tripID { last.load?.cancel() }
        }
        if (quickOpens[window]?.number ?? 0) < number { quickOpens[window] = QuickOpen(number: number, tripID: tripID) }
    }
    /// A trip being read whole, for every call that needs it: a screen that asks ten things of a trip nobody holds open must not read it ten times.
    private struct FullLoad { let id: Int, drops: Int; let task: Task<OpenTrip, any Error>; var waiters = 0 }
    private var fullLoads: [UUID: FullLoad] = [:]
    private var loadCount = 0, openedLoad = 0
    /// Counts the times something other than a load changed the open trip (an edit drops it): what a load begun before read is not kept then.
    private var drops = 0, keepsLoads = false
    /// The quickly opened trip whose `trip.linesReady` has not been sent yet.
    private var linesOwed: UUID?
    /// Puts a loaded trip in as the open one. One trip is kept open, as on the Mac: a second would hold its routes in memory for nothing.
    private func keep(_ trip: OpenTrip, _ tripID: UUID, load: Int) {
        keepsLoads = true
        opened = [tripID: trip]
        keepsLoads = false
        openedLoad = load
    }
    /// Waits for a whole read of a trip; one that every waiting call was cancelled out of stops.
    private func value(of load: FullLoad, _ tripID: UUID) async throws -> OpenTrip {
        fullLoads[tripID]?.waiters += 1
        defer { if fullLoads[tripID]?.id == load.id { fullLoads[tripID]?.waiters -= 1 } }
        let id = load.id
        return try await withTaskCancellationHandler { try await load.task.value } onCancel: { Task { await self.leave(id, of: tripID) } }
    }
    private func leave(_ id: Int, of tripID: UUID) {
        guard let load = fullLoads[tripID], load.id == id, load.waiters <= 1 else { return }
        load.task.cancel(); fullLoads[tripID] = nil
    }
    private func passedOver(_ tripID: UUID) -> Bool {
        guard let number = Self.requestNumber, let last = quickOpens[number / 1_000_000_000] else { return false }
        return last.number > number && last.tripID != tripID
    }
    var snapshot: LibrarySnapshot? { didSet { browsing = nil; snapshotAt = Date(); snapshotStale = false } }
    private var snapshotAt = Date.distantPast
    /// While a job (a folder being added) changes the library, the screen's polling reads (the heading, the trip list) reuse a
    /// snapshot up to 1.5 s old: working one out takes a read of every photo and a look at every file, which a poll
    /// made several times a second would repeat beside the job. The reads right after the job always refresh.
    /// As on the Mac, the library is read again when something changed it (a write, or a job that has ended) or when the screen asks
    /// (`refresh`, the Mac's 폴더 연결 상태 새로고침), not on every list of trips or summary: a read of every photo and a look at every
    /// file took 7 s on a 6,800-photo library on Windows. While a job runs a poll may use a snapshot up to 1.5 s old.
    private var snapshotStale = true
    private var snapshotMayBeReused: Bool { snapshot != nil && (job != nil ? Date().timeIntervalSince(snapshotAt) < 1.5 : !snapshotStale) }
    /// The photos' shown times and days for this snapshot (`PhotoCaptureDisplayIndex`), made when first asked.
    private var browsing: PhotoCaptureDisplayIndex?
    /// The trip editor's photo times, read once per editor (`TripPhotoPeriodCatalog`).
    private var editorCatalog: (key: String, catalog: TripPhotoPeriodCatalog)?
    /// The place data's names for the library's spots, read when 사진 정보 first needs one.
    private var areaNames: [String: OfflinePlaceNameSet.Entry]?
    var opened: [UUID: OpenTrip] = [:] { didSet { openedGeneration &+= 1; if !keepsLoads { drops &+= 1 } } }
    /// Bumped whenever the open trip or the trips kept open change: the same day.itinerary asked while one is being read, with nothing changed since, shares its answer.
    private var openedGeneration = 0
    private var itineraryFlights: [String: Task<DayItineraryResult, Error>] = [:]
    /// Off Darwin on unless TRAILBACKD_PARALLEL_READS=0 (on Windows a neighbour day re-read 1.7 s -> 0.15 s). On the Mac only with =1: the
    /// Swift 6.4 runtime stops a local function of the actor that runs on a detached task (day.photos).
    #if os(macOS)
    static let parallelReads = ProcessInfo.processInfo.environment["TRAILBACKD_PARALLEL_READS"] == "1"
    #else
    static let parallelReads = ProcessInfo.processInfo.environment["TRAILBACKD_PARALLEL_READS"] != "0"
    #endif
    var thumbnailListing: (folder: String, changed: Date, names: Set<String>)?
    /// The listing being read (`thumbnailNames`).
    var thumbnailRead: Task<(folder: String, changed: Date?, names: Set<String>), Never>?
    /// The map camera's steps and grid cells last used, by trip and day: a small pan or zoom keeps them,
    /// as the Mac app's map does (`RecallMapProjection.make(previous:)`, `RecallMapClusterRequest.Cells`).
    /// The trip's own places for the place search, by trip revision (`RecallMapSearchTrip`).
    private var searchTrips: [UUID: RecallMapSearchTrip] = [:]
    var mapCameras: [String: (projection: RecallMapProjection, cells: RecallMapClusterRequest.Cells)] = [:]
    /// The world's time zones and the airport list are read when first needed, not when the program starts (they were most of
    /// the time before `hello` could be answered); `hello` says whether their files are there.
    private let resourcesFolder: URL?
    lazy var timeZones: WorldTimeZoneIndex? = {
        guard let zones = resourcesFolder?.appendingPathComponent("TimeZones", isDirectory: true) else { return nil }
        return try? WorldTimeZoneIndex.expanded(compressed: zones.appendingPathComponent("WorldTimeZones.jtz.lzfse"), manifest: zones.appendingPathComponent("Manifest.json"))
    }()
    private lazy var airports: AirportCatalog? = {
        guard let folder = resourcesFolder?.appendingPathComponent("Airports", isDirectory: true) else { return nil }
        return try? Self.airportCatalog(folder)
    }()
    private let previewDirectory: URL
    var previewFolder: URL { previewDirectory }
    /// The book's fonts: `<resources>/Fonts` (Pretendard, its `PDF/` TrueType copies).
    let bookFonts: URL?
    /// Writes one notification line (no id): a job's progress and its end.
    let notify: @Sendable (Data) -> Void
    /// The one library task running, as the Mac app runs one at a time (`ArchiveStore.perform`).
    var job: (id: UUID, task: Task<Void, Never>)? { didSet { if job == nil { snapshotStale = true } } }
    /// What the running job last showed, for the "busy" answers and for 멈추는 중.
    var jobActivity: String?
    var idleReading = IdleReadingState()
    /// The folder watch (새 사진 자동 추가) of the open library and the trip the owner looked at last, where new photos join.
    private var watcher: PhotoWatcher?
    var shownTripID: UUID?
    /// What each in-place edit replaced, by undo token, so ⌘Z can write it back (`ArchiveStore.setCaptureTimes`,
    /// `setPhotoPlaces`): an undo is itself an edit, and gives a token for its redo.
    var undoSteps: [UUID: (name: String, step: EditStep)] = [:]
    enum EditStep: Sendable {
        case clocks([UUID: ClockParameters?]), places([UUID: PhotoPlaceSetting])
        /// A sign's place dismissed (undone: offered again) or offered again (undone: dismissed).
        case signAnswer(tripID: UUID, suggestion: SignPlaceSuggestion, dismissed: Bool)
        /// A drawn route handed back to the automatic lines (`retract`), drawn again as last drawn, or one revision drawn again.
        case retractRoute(UUID), restoreRoute(UUID), restoreRouteRevision(routeID: UUID, revisionID: UUID)
        /// 자동 경로로 되돌리기 taken back (`putBack` false) or put back again: the parts and the rows they now stand as.
        case hopParts(HopParts, putBack: Bool)
        /// Photos taken out of a trip or put back, with the day records the change rewrote and the analysis it was made from.
        case membership(tripID: UUID, removing: Set<UUID>, adding: Set<UUID>, journals: [JournalPhotoRemoval], roadsFrom: UUID?)
        /// A day record's blocks as they were before an edit made in the itinerary.
        case notebook(tripID: UUID, dayID: String, cells: [JournalCell])
        /// One day's ruled-out modes as they were (이날 타지 않은 이동 수단).
        case dayModes(tripID: UUID, dayID: String, modes: Set<TravelMode>)
        /// Several steps taken back as one (an edit and the places it wrote), and the questions asked about it.
        case together([UUID], withdraws: [UUID])
        /// Photos put in the 임시 보관함 (`held`) or taken out of it.
        case tray(tripID: UUID, photoIDs: [UUID], held: Bool)
        /// Photos put in another day, or back in their own (nil), as they stood before.
        case dayPlacement(tripID: UUID, changes: [UUID: String?])
        /// A landmark answer taken back (`visit` as it was before the answer, `redo` the answer), or given again.
        /// Place stop revisions written (the inverse of an earlier write): a stop that was not there is removed.
        case placeStops(tripID: UUID, revisions: [TripPlaceStop])
        /// A join or cut taken back (`putBack` false) or put back again.
        /// Photos hidden from the itinerary and the map (숨긴 사진), or shown again.
        /// A received photo's estimate confirmed, rejected or reopened, with the decision a reopen takes back.
        case estimate(EstimateDecisionParams)
        /// A photo's place decision (기록된 위치 / 추정 위치) put back to what it was.
        case placement(tripID: UUID, photoID: UUID, choice: PhotoPlacementChoice.Choice?)
        case hidden(tripID: UUID, photoIDs: [UUID], hidden: Bool)
        case moveJoin(tripID: UUID, chainID: UUID, putBack: Bool)
        case landmarkClear(tripID: UUID, visit: RecallLandmarkVisit, redo: LandmarkVisitAnswer.Decision)
        case landmarkAnswer(tripID: UUID, visit: RecallLandmarkVisit, decision: LandmarkVisitAnswer.Decision)
    }
    /// The questions asked under a block after an edit (이어서 묻기, `EditFollowUp`), until answered or withdrawn.
    var followUps: [UUID: (info: FollowUpInfo, accept: FollowUpAction)] = [:]
    enum FollowUpAction: Sendable {
        /// The photos take these places (묶음 위치로, 맞추기).
        case places([UUID: PhotoPlaceSetting], name: String)
        /// 원래 위치로: the photos still at the place the edit gave them go back to the places they had.
        case putBack(before: [UUID: PhotoPlaceSetting], written: [UUID: PhotoPlaceSetting])
        /// 모두 옮기기: the same camera's photos take these clocks.
        case clocks([UUID: ClockParameters?], name: String)
    }
    /// The drawn-leg router of the open library (`ArchiveStore.ownerRouteLegRouter`), kept while its areas stay the same.
    private var legRouter: OwnerRouteLegRouter?
    /// The moves whose road was looked for once on opening a trip (`ArchiveStore.ownerRoadSearches`).
    var followedRoads: [UUID: Set<UUID>] = [:]
    /// Edits made within `editRecalculationDelay` of each other are recalculated in one pass (`scheduleEditRecalculation`).
    private var editRecalculation: (task: Task<Void, Never>, retimed: Set<UUID>, replaced: Set<UUID>, previousTimes: [Date])?
    /// Days whose ruled-out modes changed, worked out again one at a time a moment after the last change
    /// (`ArchiveStore.dayUnusedModeDays`, `recalculateDayUnusedModeDays`).
    private var dayModeDays: [UUID: Set<String>] = [:]
    private var dayModeRecalculation: Task<Void, Never>?
    /// What each trip's last whole route pass still covers (`ArchiveStore.itinerary.tripWidePasses`).
    private var tripWidePasses: [UUID: TripWidePass] = [:]
    /// Trips already offered their missing map areas after a route run (`ArchiveStore.mapDataOfferedTripIDs`),
    /// and the runs that end with that offer now (`JobDone.offersMapData`).
    private var mapDataOfferedTripIDs: Set<UUID> = []
    private var mapDataOffers: Set<UUID> = []
    /// The route pass queued for a trip by edits made while other work ran (`ArchiveStore.recalculateSoon`).
    private var queuedRoutePasses: [UUID: QueuedRoutePass] = [:]
    /// The book preview being made (`book.render`). Separate from `job`, as the Mac's book sheet builds its
    /// preview beside the library's tasks; a newer build replaces it.
    var bookJob: (id: UUID, task: Task<Void, Never>)?
    /// The book's map pictures, by trip, kept while the library is open: a second preview asks the screen for none again.
    var bookMaps: [UUID: BookMapSnapshots] = [:]
    /// The last previews made, by PDF path, for `book.savePDF`.
    var books: [String: BookExportResult] = [:]
    var bookOrder: [String] = []
    /// Requests this core sent to the screen (`map.snapshot`), waiting for its answer, by id.
    var asked: [String: CheckedContinuation<Result<JSONValue, ServiceError>, Never>] = [:]
    var askedCount = 0

    /// - Parameters:
    ///   - resources: a folder holding `TimeZones/` and `Airports/` as the Mac app bundles them
    ///     (`Sources/Journey/Resources`). Without it days follow the trip's own time zone instead of where
    ///     each photo was taken, and only a hop's length and speed make it a flight.
    ///   - previewDirectory: where `photo.preview` writes its JPEGs; a temporary folder by default.
    public init(resources: URL?, previewDirectory: URL? = nil, notify: @escaping @Sendable (Data) -> Void = { _ in }) {
        self.notify = notify
        bookFonts = resources?.appendingPathComponent("Fonts", isDirectory: true)
        resourcesFolder = resources
        if let resources { LocationTimeZone.bundledTable = resources.appendingPathComponent("TimeZones", isDirectory: true).appendingPathComponent("zone.tab").path }
        self.previewDirectory = previewDirectory
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-previews", isDirectory: true)
    }

    /// Answers one line of input. Nil for a notification (a request without an id), which gets no answer.
    private static let changesSnapshot: Set<String> = ["trip.save", "trip.delete", "trip.removePhotos", "trip.addPhotos", "trip.import", "sources.relink", "sources.remove"]

    public func handle(_ line: Data) async -> Data? {
        let request: RPC.Request
        do { request = try RPC.decoder.decode(RPC.Request.self, from: line) }
        catch { return Self.failure(id: .null, ServiceError.parse("The line is not a JSON-RPC request.")) }
        // The screen's answer to a request this core sent it (`map.snapshot`).
        if request.method == nil, case .string(let id)? = request.id, id.hasPrefix("core-") {
            answered(id, request.result, request.error)
            return nil
        }
        guard request.jsonrpc == "2.0", let method = request.method else {
            return Self.failure(id: request.id ?? .null, ServiceError.invalidRequest("Expected jsonrpc \"2.0\" and a method."))
        }
        let waiting = ImportYield.callBegan()
        defer { ImportYield.callEnded(waiting) }
        let crumb = Breadcrumb.shared.begin(method)
        defer { Breadcrumb.shared.end(crumb) }
        do {
            var number: Int?
            if case .int(let id)? = request.id { number = id }
            let result = try await Self.$requestNumber.withValue(number) {
                try await Self.$isScreenRead.withValue(Self.screenReads.contains(method)) { try await perform(method, params: request.params) }
            }
            // What these change is read again when next asked (the library snapshot holds the trips and the folders' links).
            if Self.changesSnapshot.contains(method) { snapshot = nil }
            guard let id = request.id else { return nil }
            return try result(id)
        } catch let error as ServiceError {
            return request.id.map { Self.failure(id: $0, error) }
        } catch JournalError.changed {
            return request.id.map { Self.failure(id: $0, ServiceError(kind: "changed", message: JournalError.changed.errorDescription ?? "Changed.")) }
        } catch is CancellationError {
            return request.id.map { Self.failure(id: $0, ServiceError(kind: "cancelled", message: "Cancelled.")) }
        } catch {
            return request.id.map { Self.failure(id: $0, ServiceError(error)) }
        }
    }

    /// Runs a method and returns how to write its answer for an id.
    private func perform(_ method: String, params: JSONValue?) async throws -> @Sendable (JSONValue) throws -> Data {
        // Without the system's zone files Foundation's date formatters stop the whole program on the first named zone (a trip
        // saved, a photo's time shown): refuse with words instead.
        if method != "hello", !Self.hasSystemTimeZoneData {
            throw ServiceError(kind: "timeZoneDataMissing", message: "시간대 자료(tzdata)가 이 컴퓨터에 없습니다. 설치한 뒤 다시 실행하세요. (Debian·Ubuntu: sudo apt install tzdata) / The system time zone data (tzdata) is missing. Install it and start again.")
        }
        switch method {
        case "hello":
            let input = try Self.optionalParams(HelloParams.self, params)
            if let asked = input?.protocolVersion, asked != RPC.protocolVersion {
                throw ServiceError(kind: "protocolMismatch", message: "This core speaks protocol \(RPC.protocolVersion), not \(asked).")
            }
            return Self.success(HelloResult(protocolVersion: RPC.protocolVersion, core: Self.coreVersion, methods: Self.methods,
                                            timeZonesLoaded: resourcesFolder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("TimeZones/WorldTimeZones.jtz.lzfse").path) } ?? false,
                                            airportsLoaded: resourcesFolder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Airports").path) } ?? false,
                                            systemTimeZoneData: Self.hasSystemTimeZoneData ? nil : false))
        case "library.open":
            return Self.success(try await openLibrary(try Self.params(OpenLibraryParams.self, params)))
        case "library.close":
            closeLibrary()
            return Self.success(ClosedResult(closed: true))
        case "trips.list":
            return Self.success(try await tripSummaries(refreshing: !snapshotMayBeReused || (try? Self.params(RefreshParams.self, params))?.refresh == true))
        case "hop.otherNames":
            let (snapshot, _) = try await currentSnapshot(refreshing: false)
            return Self.success(OtherNamesResult(names: RecallOtherMode.recentNames(snapshot.trips.reviews)))
        case "settings.maps":
            return Self.success(try await settingsMaps(nil))
        case "settings.setMaps":
            return Self.success(try await settingsMaps(try Self.params(SetMapsParams.self, params)))
        case "settings.deleteAutomaticAreas":
            return Self.success(try await deleteAutomaticAreas())
        case "settings.clearRouteCache":
            try JourneyLocalCaches.clear(JourneyLocalCaches.roadAccessDirectory)
            return Self.success(try await settingsMaps(nil))
        case "settings.models":
            return Self.success(try await settingsModels())
        case "settings.setModel":
            UserDefaults.standard.set(try Self.params(SetModelParams.self, params).model, forKey: LocalPhotoPlaceJudge.chosenModelKey)
            return Self.success(try await settingsModels())
        case "settings.rereadScenes":
            let cleared = try await openSession().forgetAIRequestOutcomes(feature: .sceneReading)
            return Self.success(ClearedResult(cleared: cleared))
        case "signs.suggestions":
            return Self.success(try await signSuggestions(try Self.params(SignTripParams.self, params).tripID))
        case "signs.read":
            return Self.success(try await startSignReading(try Self.params(SignTripParams.self, params).tripID))
        case "signs.accept":
            return Self.success(try await acceptSign(try Self.params(SignAcceptParams.self, params)))
        case "signs.dismiss":
            return Self.success(try await dismissSign(try Self.params(SignAcceptParams.self, params)))
        case "sources.watch":
            return Self.success(try await watchSource(try Self.params(WatchParams.self, params)))
        case "sources.watchStatus":
            return Self.success(await watchStatuses())
        case "sources.watchReport":
            return Self.success(try await watchReport(try Self.params(SourceParams.self, params)))
        case "trip.open":
            let input = try Self.params(TripParams.self, params)
            if input.deferLines == true { try beginQuickOpen(input.tripID) }
            shownTripID = input.tripID
            let opened = try await openTrip(input.tripID, reloading: input.current != true, quick: input.deferLines == true)
            startIdleReading()
            return Self.success(opened)
        case "trip.map":
            let input = try Self.params(MapParams.self, params)
            return Self.success(try await map(tripID: input.tripID, day: input.day, photos: input.photos ?? true))
        case "day.photos":
            let input = try Self.params(DayParams.self, params)
            return Self.success(try await dayPhotos(tripID: input.tripID, day: input.day))
        case "day.itinerary":
            let input = try Self.params(DayParams.self, params)
            let answer = try await sharedDayItinerary(tripID: input.tripID, day: input.day)
            // The first screen is up: the integrity check a deferred opening held back may read the file a few seconds later,
            // once the thumbnails, the map and the settings reads that follow the first day have been answered from a quiet disk.
            if let held = session, !checkRelease {
                checkRelease = true
                Task.detached(priority: .utility) { [weak self] in
                    try? await Task.sleep(nanoseconds: 12_000_000_000)
                    // A trip still drawing its lines (`trip.linesReady` not sent yet) reads the same file: its end releases the check instead.
                    if await self?.refinesRunning ?? 0 == 0 { await held.releaseCheck() }
                }
            }
            return Self.success(answer)
        case "journal.insert":
            let input = try Self.params(JournalInsertParams.self, params)
            let title = input.title ?? ""
            // A memo is saved with its first word, never empty (`JournalEditorDraft.dropNewNoteIfEmpty`).
            guard !(title + input.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ServiceError.invalidParams("A memo is saved once it holds a word: send its first text.")
            }
            let cell = JournalCell(kind: .note)
            return Self.success(try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: cell.id) { notebook, times in
                try notebook.insertInItinerary(cell, before: input.beforePhotoID, times: times)
                try notebook.updateText(cellID: cell.id, title: title, text: input.text)
            })
        case "journal.setText":
            let input = try Self.params(JournalTextParams.self, params)
            return Self.success(try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: input.cellID) { notebook, _ in
                guard let cell = notebook.cells.first(where: { $0.id == input.cellID }) else {
                    throw JournalError.invalid(String(localized: "편집할 글을 찾을 수 없습니다."))
                }
                try notebook.updateText(cellID: input.cellID, title: input.title ?? cell.title, text: input.text)
            })
        case "journal.move":
            let input = try Self.params(JournalMoveParams.self, params)
            guard (input.by != nil) != (input.beforePhotoID != nil || input.toEnd == true) else {
                throw ServiceError.invalidParams("Send one of by, beforePhotoID or toEnd.")
            }
            return Self.success(try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: input.cellID) { notebook, times in
                if let by = input.by { try notebook.moveInItinerary(cellID: input.cellID, by: by) }
                else { try notebook.moveInItinerary(cellID: input.cellID, before: input.beforePhotoID, times: times) }
            })
        case "journal.runOptions":
            return Self.success(try await runOptions(try Self.params(RunOptionsParams.self, params)))
        case "journal.runRefusal":
            let input = try Self.params(RunRangeParams.self, params)
            let runs = try await dayRuns(tripID: input.tripID, dayID: input.day)
            let trip = try await loadTrip(input.tripID, reloading: false)
            return Self.success(RunRefusal(refusal: Self.newRunRefusal(Self.range(input.firstPhotoID, input.lastPhotoID, in: runs), runs: runs, trip: trip)))
        case "journal.makeRun":
            // Return on the 새 묶음 bar: the chosen photos become one block of the owner's.
            let input = try Self.params(RunRangeParams.self, params)
            let trip = try await loadTrip(input.tripID, reloading: false)
            let day = try self.day(input.day, of: trip)
            return Self.success(try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: nil,
                                                      name: String(localized: "새 사진 묶음")) { notebook, _ in
                let runs = RecallDayRuns.make(events: trip.events(day: day).items, times: trip.runTimes(day: day), cells: notebook.cells)
                let range = Self.range(input.firstPhotoID, input.lastPhotoID, in: runs)
                if let refusal = Self.newRunRefusal(range, runs: runs, trip: trip) { throw JournalError.invalid(refusal) }
                guard let first = range.first, let last = range.last else { return }
                try notebook.makeRun(from: first, to: last, in: runs.day)
            })
        case "journal.mergeRun":
            return Self.success(try await mergeRun(try Self.params(RunPhotoParams.self, params)))
        case "day.modes":
            let input = try Self.params(DayParams.self, params)
            return Self.success(try await dayModes(tripID: input.tripID, dayID: input.day))
        case "day.setUnusedMode":
            let input = try Self.params(DayModeParams.self, params)
            guard let mode = TravelMode(rawValue: input.mode) else { throw ServiceError.invalidParams("Unknown mode \(input.mode)") }
            let trip = try await loadTrip(input.tripID, reloading: false)
            let day = try self.day(input.day, of: trip)
            var modes = trip.workspace.unusedModes(onDay: day.id)
            if input.unused { modes.insert(mode) } else { modes.remove(mode) }
            return Self.success(try await setDayUnusedModes(modes, tripID: input.tripID, dayID: day.id))
        case "map.places":
            return Self.success(try await mapPlaces(try Self.params(MapPlacesParams.self, params)))
        case "edit.answer":
            let input = try Self.params(FollowUpAnswerParams.self, params)
            return Self.success(try await answerFollowUp(input.followUpID, accept: input.accept))
        case "journal.unmakeRun":
            let input = try Self.params(JournalCellParams.self, params)
            let trip = try await loadTrip(input.tripID, reloading: false)
            let day = try self.day(input.day, of: trip)
            return Self.success(try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: nil,
                                                      name: String(localized: "묶음 풀기")) { notebook, _ in
                try notebook.unmakeRun(cellID: input.cellID, times: trip.runTimes(day: day))
            })
        case "journal.realign":
            return Self.success(try await realignJournal(try Self.params(JournalRealignParams.self, params)))
        case "journal.restorePoints":
            return Self.success(try await journalRestorePoints(try Self.params(RestorePointsParams.self, params)))
        case "journal.restore":
            return Self.success(try await restoreJournal(try Self.params(JournalRestoreParams.self, params)))
        case "route.followMissing":
            return Self.success(try await followMissingRoads(try Self.params(TripParams.self, params).tripID))
        case "map.setBundleShape":
            return Self.success(try await setBundleShape(try Self.params(BundleShapeParams.self, params)))
        case "journal.setCover":
            let input = try Self.params(RunCoverParams.self, params)
            return Self.success(try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: input.cellID,
                                                      name: String(localized: "대표 사진")) { notebook, _ in
                guard var changed = notebook.cells.first(where: { $0.id == input.cellID }) else { return }
                changed.coverPhotoID = input.photoID; try notebook.update(changed)
            })
        case "journal.remove":
            let input = try Self.params(JournalCellParams.self, params)
            return Self.success(try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: nil) { notebook, _ in
                guard let cell = notebook.cells.first(where: { $0.id == input.cellID }) else {
                    throw JournalError.invalid(String(localized: "편집할 글을 찾을 수 없습니다."))
                }
                // A photo block of the owner's is taken apart, not deleted: its photos stay in the day.
                guard cell.photoIDs.isEmpty else { throw ServiceError(kind: "unsupported", message: "Taking a photo block apart is not here yet.") }
                _ = try notebook.remove(cellID: input.cellID)
            })
        case "trip.analyze":
            return Self.success(try await startAnalysis(try Self.params(AnalyzeParams.self, params)))
        case "hop.setMode":
            return Self.success(try await setHopMode(try Self.params(HopModeParams.self, params)))
        case "photo.setTime":
            return Self.success(try await setPhotoTime(try Self.params(PhotoTimeParams.self, params)))
        case "photo.setClockZone":
            return Self.success(try await setClockZone(try Self.params(PhotoClockZoneParams.self, params)))
        case "photo.clockZones":
            return Self.success(try await clockZones(try Self.params(PhotoClockZonesParams.self, params)))
        case "photo.shiftTimes":
            return Self.success(try await shiftPhotoTimes(try Self.params(PhotoShiftParams.self, params)))
        case "photo.setPlaces":
            return Self.success(try await setPhotoPlaces(try Self.params(PhotoPlacesParams.self, params)))
        case "photo.restoreClock":
            return Self.success(try await restoreClock(try Self.params(RevisionParams.self, params).revisionID))
        case "photo.restoreLocation":
            return Self.success(try await restoreLocation(try Self.params(RevisionParams.self, params).revisionID))
        case "photo.restoreGPS":
            return Self.success(try await restoreGPS(try Self.params(PreviewParams.self, params).photoID))
        case "files.panel":
            return Self.success(try await filePanel(try Self.params(FilePanelParams.self, params)))
        case "journal.groups":
            return Self.success(try await notebookGroups(try Self.params(NotebookGroupsParams.self, params)))
        case "air.stops":
            return Self.success(try await airStops(try Self.params(AirStopsParams.self, params)))
        case "network.prepareExtent":
            return Self.success(try await prepareNetworkExtents(try Self.optionalParams(NetworkPrepareParams.self, params)))
        case "network.import":
            return Self.success(try await importNetwork(try Self.params(NetworkImportParams.self, params)))
        case "evidence.import":
            return Self.success(try await startEvidenceImport(try Self.params(EvidenceImportParams.self, params)))
        case "trip.export":
            return Self.success(try await startTripExport(try Self.params(TripExportParams.self, params)))
        case "trip.import":
            return Self.success(try startTripImport(try Self.params(PathParams.self, params).path))
        case "library.backup":
            return Self.success(try startBackup(try Self.params(PathParams.self, params).path))
        case "maps.estimate":
            return Self.success(try await estimateMapData(try Self.params(MapsEstimateParams.self, params)))
        case "maps.fetch":
            let input = try Self.params(MapsFetchParams.self, params)
            return Self.success(try await startMapFetch(tripID: input.tripID, publicServer: input.publicServer,
                                                        thenAsk: input.thenAsk ?? false, quietly: input.quietly ?? false))
        case "hop.revert":
            return Self.success(try await revertHop(try Self.params(HopRevertParams.self, params)))
        case "trip.removePhotos":
            let input = try Self.params(TripPhotosParams.self, params)
            return Self.success(try await changeMembership(tripID: input.tripID, removing: Set(input.photoIDs), adding: [], journals: [], roadsFrom: nil))
        case "photo.moveToDay":
            return Self.success(try await moveToDay(try Self.params(PhotoMoveToDayParams.self, params)))
        case "photo.returnToCaptureDay":
            return Self.success(try await returnToCaptureDay(try Self.params(PhotoReturnToDayParams.self, params)))
        case "hop.endTarget":
            return Self.success(try await hopEndTargetInfo(try Self.params(HopEndParams.self, params)))
        case "hop.endChange":
            return Self.success(try await changeHopEnd(try Self.params(HopEndParams.self, params)))
        case "itinerary.gaps":
            return Self.success(try await itineraryGaps(try Self.params(ItineraryGapsParams.self, params)))
        case "itinerary.land":
            return Self.success(try await landItineraryPhotos(try Self.params(ItineraryLandParams.self, params)))
        case "gap.photos":
            return Self.success(try await gapPhotos(try Self.params(GapPhotosParams.self, params)))
        case "trip.addPhotos":
            return Self.success(try await addTripPhotos(try Self.params(TripAddPhotosParams.self, params)))
        case "route.draft":
            return Self.success(try await routeDraft(try Self.params(RouteDraftParams.self, params)))
        case "route.leg":
            return Self.success(try await routeLeg(try Self.params(RouteLegParams.self, params)))
        case "route.save":
            return Self.success(try await saveRoute(try Self.params(RouteSaveParams.self, params)))
        case "route.erase":
            return Self.success(try await eraseRoute(try Self.params(RouteIDParams.self, params).routeID))
        case "trip.setTray":
            return Self.success(try await setTray(try Self.params(TraySetParams.self, params)))
        case "photo.decideEstimate":
            let input = try Self.params(EstimateDecisionParams.self, params)
            return Self.success(try await decideReceivedPhoto(input))
        case "photo.choosePlacement":
            return Self.success(try await choosePlacement(try Self.params(PlacementChoiceParams.self, params)))
        case "photo.hide":
            let input = try Self.params(PhotoHideParams.self, params)
            return Self.success(try await hidePhotos(tripID: input.tripID, ids: input.photoIDs, hidden: input.hidden))
        case "move.join":
            return Self.success(try await saveMoveJoin(try Self.params(MoveJoinParams.self, params)))
        case "suggestions.list":
            return Self.success(try await suggestions(try Self.params(SuggestionsParams.self, params)))
        case "suggestion.accept":
            return Self.success(try await answerSuggestion(try Self.params(SuggestionAnswerParams.self, params), accept: true))
        case "suggestion.dismiss":
            return Self.success(try await answerSuggestion(try Self.params(SuggestionAnswerParams.self, params), accept: false))
        case "suggestions.acceptAll":
            return Self.success(try await acceptAllSuggestions(try Self.params(SuggestionAllParams.self, params)))
        case "placeStop.save":
            return Self.success(try await savePlaceStop(try Self.params(PlaceStopSaveParams.self, params)))
        case "block.rename":
            return Self.success(try await renameBlock(try Self.params(BlockRenameParams.self, params)))
        case "placeStop.remove":
            return Self.success(try await removePlaceStop(try Self.params(PlaceStopRemoveParams.self, params)))
        case "landmark.visits":
            return Self.success(try await landmarkVisits(try Self.params(TripParams.self, params).tripID))
        case "landmark.answer":
            return Self.success(try await answerLandmark(try Self.params(LandmarkAnswerParams.self, params)))
        case "edit.undo":
            return Self.success(try await undoEdit(try Self.params(UndoParams.self, params).token))
        case "roadFile.datasets": return Self.success(try await roadDatasets())
        case "roadFile.choices": return Self.success(try await roadChoices(try Self.params(RoadChoicesParams.self, params).tripID))
        case "roadFile.setChoices": return Self.success(try await setRoadChoices(try Self.params(RoadSetChoicesParams.self, params)))
        case "roadFile.legs": return Self.success(try await roadLegs(try Self.params(RoadLegsParams.self, params)))
        case "journal.attach": return Self.success(try await attachToJournal(try Self.params(JournalAttachParams.self, params)))
        case "journal.attachment": return Self.success(try journalAttachment(try Self.params(JournalAttachmentParams.self, params).id))
        case "clock.doubts": return Self.success(try await clockDoubts(try Self.params(ClockDoubtsParams.self, params).tripID))
        case "clock.answerDoubt": return Self.success(try await answerClockDoubt(try Self.params(ClockDoubtAnswerParams.self, params)))
        case "scenes.status": return Self.success(scenesStatus())
        case "scenes.setIdle": return Self.success(await scenesSetIdle(try Self.params(ScenesIdleParams.self, params).on))
        case "scenes.pause": return Self.success(scenesPause())
        case "scenes.resume": return Self.success(scenesResume())
        case "settings.localAI":
            return Self.success(await localAISettings())
        case "settings.setLocalAI":
            let input = try Self.params(LocalAISwitches.self, params)
            if let on = input.sceneReading { UserDefaults.standard.set(on, forKey: LocalAIFeature.sceneReading.defaultsKey) }
            return Self.success(await localAISettings())
        case "photos.semanticPolicy":
            return Self.success(try await semanticPolicy())
        case "photos.setSemanticPolicy":
            return Self.success(try await setSemanticPolicy(try Self.params(SemanticPolicyParams.self, params)))
        case "photos.semanticSearch":
            return Self.success(try await semanticSearch(try Self.params(SemanticSearchParams.self, params)))
        case "ai.state": return Self.success(try await aiState(try Self.params(AIStateParams.self, params)))
        case "ai.models": return Self.success(try await aiModels())
        case "ai.setPolicy": return Self.success(try await aiSetPolicy(try Self.params(AISetPolicyParams.self, params)))
        case "ai.readPhoto": return Self.success(try await aiReadPhoto(try Self.params(AIReadParams.self, params)))
        case "ai.correlate": return Self.success(try await aiCorrelate(try Self.params(AICorrelateParams.self, params)))
        case "ai.run": return Self.success(try await aiRun(try Self.params(AIRunParams.self, params)))
        case "ai.cancelQueued": return Self.success(try await aiCancelQueued(try Self.params(AIJobParams.self, params)))
        case "ai.review": return Self.success(try await aiReview(try Self.params(AIReviewParams.self, params)))
        case "ai.restoreReview": return Self.success(try await aiRestoreReview(try Self.params(AIReviewIDParams.self, params)))
        case "ai.raw": return Self.success(try await aiRaw(try Self.params(AIResultParams.self, params)))
        case "places.search":
            return Self.success(try await searchPlaces(try Self.params(PlaceSearchParams.self, params)))
        case "map.photoGroups":
            return Self.success(try await photoGroups(try Self.params(PhotoGroupsParams.self, params)))
        case "library.summary":
            return Self.success(try await librarySummary(refreshing: (try? Self.params(RefreshParams.self, params))?.refresh == true))
        case "library.contentToken":
            return Self.success(LibraryContentTokenResult(token: try openSession().contentToken.value()))
        case "photos.days":
            return Self.success(try await photoDays(try Self.optionalParams(PhotoDaysParams.self, params) ?? PhotoDaysParams()))
        case "library.create":
            return Self.success(try await createLibrary(try Self.params(CreateLibraryParams.self, params)))
        case "trip.draft":
            return Self.success(try await tripDraft(try Self.optionalParams(TripDraftParams.self, params) ?? TripDraftParams()))
        case "trip.periodPhotos":
            return Self.success(try await periodPhotos(try Self.params(PeriodPhotosParams.self, params)))
        case "trip.save":
            return Self.success(try await saveTrip(try Self.params(SaveTripParams.self, params)))
        case "trip.delete":
            return Self.success(try await deleteTrip(try Self.params(TripParams.self, params).tripID))
        case "sources.add":
            let input = try Self.params(AddSourceParams.self, params)
            let folder = URL(fileURLWithPath: input.path, isDirectory: true)
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory), directory.boolValue else {
                throw ServiceError.notFound("The folder at \(input.path)")
            }
            return Self.success(try startImport(activity: PhotoImportText.adding) { session, progress in
                try await session.reference(folder: folder, progress: progress)
            })
        case "sources.rescan":
            let input = try Self.params(SourceParams.self, params)
            return Self.success(try startImport(activity: PhotoImportText.rescanning) { session, progress in
                try await session.rescan(sourceID: input.sourceID, progress: progress)
            })
        case "sources.relink":
            return Self.success(try await relinkSource(try Self.params(RelinkParams.self, params)))
        case "sources.remove":
            return Self.success(try await removeSource(try Self.params(SourceParams.self, params).sourceID))
        case "sources.removal":
            let input = try Self.params(SourceParams.self, params)
            let (snapshot, _) = try await currentSnapshot(refreshing: false)
            guard let source = snapshot.sources.first(where: { $0.id == input.sourceID }) else { throw ServiceError.notFound("Source \(input.sourceID)") }
            // No folder is watched for new photos here yet.
            let question = LibraryRemovalText.folder(source.record.name, sourceID: source.id, photos: snapshot.photos,
                                                     trips: snapshot.trips.trips, watched: false)
            return Self.success(RemovalQuestion(title: question.title, message: question.message, action: question.action))
        case "trip.removal":
            let input = try Self.params(TripParams.self, params)
            let (snapshot, _) = try await currentSnapshot(refreshing: false)
            guard let trip = snapshot.trips.trips.first(where: { $0.trip.id == input.tripID })?.trip else { throw ServiceError.notFound("Trip \(input.tripID)") }
            let question = LibraryRemovalText.trip(trip)
            return Self.success(RemovalQuestion(title: question.title, message: question.message, action: question.action))
        case "photo.info":
            return Self.success(try await photoInfo(try Self.params(PhotoParams.self, params).photoID))
        case "job.cancel":
            let input = try Self.params(JobParams.self, params)
            if let bookJob, bookJob.id == input.jobID { bookJob.task.cancel(); return Self.success(ClosedResult(closed: true)) }
            guard let job, job.id == input.jobID else { throw ServiceError.notFound("Job \(input.jobID)") }
            // 멈추기 ends the route work for good, as on the Mac ("다시 누르면 남은 이동만 찾습니다"): edits queued behind it must not
            // start the next pass the moment this one stops, which showed as 멈추기 that kept coming back.
            queuedRoutePasses = [:]
            job.task.cancel()
            if let data = try? RPC.encoder.encode(RPC.Notification(method: "job.progress", params: JobProgress(
                jobID: job.id, activity: String(localized: "멈추는 중…"), help: nil, fraction: nil, canCancel: false))) { notify(data) }
            return Self.success(ClosedResult(closed: true))
        case "photo.thumbs":
            let input = try Self.params(ThumbsParams.self, params)
            return Self.success(try await thumbs(photoIDs: input.photoIDs, size: input.size ?? 320))
        case "photo.preview":
            let input = try Self.params(PreviewParams.self, params)
            return Self.success(try await preview(photoID: input.photoID, maxPixelSize: input.maxPixelSize ?? 2048))
        case "book.composition":
            return Self.success(try await bookComposition(try Self.params(BookCompositionParams.self, params)))
        case "book.saveComposition":
            return Self.success(try await saveBookComposition(try Self.params(BookSettingsParams.self, params)))
        case "book.render":
            return Self.success(try await startBook(try Self.params(BookSettingsParams.self, params)))
        case "book.savePDF":
            return Self.success(try await saveBookPDF(try Self.params(BookSaveParams.self, params)))
        case "photo.subjects":
            return Self.success(try await photoSubjects(try Self.params(PhotoParams.self, params).photoID))
        case "photo.recordSubject":
            return Self.success(try await recordPhotoSubject(try Self.params(RecordSubjectParams.self, params)))
        case "photo.removeSubject":
            return Self.success(try await removePhotoSubject(try Self.params(SubjectParams.self, params)))
        case "photo.subjectReview":
            return Self.success(try await photoSubjectReview(try Self.params(SubjectParams.self, params)))
        case "photo.timeZoneCandidates":
            return Self.success(try await timeZoneCandidates(try Self.params(TimeZoneCandidatesParams.self, params)))
        default:
            throw ServiceError.unknownMethod(method)
        }
    }

    // MARK: Library

    private func openLibrary(_ input: OpenLibraryParams) async throws -> LibraryResult {
        let url = URL(fileURLWithPath: input.path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ServiceError.notFound("The library at \(input.path)") }
        closeLibrary()
        var trace = PhaseTrace("library.open")
        let session: LibrarySession, snapshot: LibrarySnapshot
        if input.deferCheck == true {
            // The integrity check reads the whole database (minutes for a few GB on a slow drive): the screen gets its answer first,
            // writes still wait for the check, and a damaged library is closed with `library.damaged`.
            let opened = try await LibrarySession.openWithSnapshotUnconfirmed(at: url, light: true, holdCheck: true, deferFolderLooks: true)
            session = opened.session; checkRelease = false; snapshot = opened.snapshot
            if let check = opened.check {
                let path = input.path
                let checked = Task.detached(priority: .utility) { [weak self] in
                    guard check() else { await self?.libraryFailedCheck(session, path: path); return false }
                    await session.raiseDeferredFormat()
                    await session.keepHeldStreetDistances()
                    return true
                }
                libraryCheck = Task.detached(priority: .utility) { _ = await checked.value }
                roadAreaIndex = Task.detached(priority: .utility) {
                    if await checked.value, !Task.isCancelled { try? await session.addNetworkDatasetIndexIfMissing() }
                }
            }
        } else {
            (session, snapshot) = try await LibrarySession.openWithSnapshot(at: url, light: true)
            roadAreaIndex = Task.detached(priority: .utility) { try? await session.addNetworkDatasetIndexIfMissing() }
        }
        trace.step("open+snapshot")
        self.session = session
        self.snapshot = snapshot
        await restoreWatches(session: session, snapshot: snapshot)
        trace.step("watches")
        return LibraryResult(libraryID: snapshot.manifest.id, title: snapshot.manifest.title.composed, path: url.path,
                             formatVersion: snapshot.manifest.formatVersion, photoCount: snapshot.photos.count,
                             unreadableRecordCount: snapshot.unreadableRecordCount, trips: try await tripSummaries(refreshing: false))
    }

    // MARK: 설정

    /// 오프라인 지도 (OpenStreetMap) and 임시 파일 in Settings; `change` sets the switch and the stores first.
    private func settingsMaps(_ change: SetMapsParams?) async throws -> SettingsMaps {
        let defaults = UserDefaults.standard
        if let change {
            if let on = change.fetchesFromInternet { defaults.set(on, forKey: OfflineRoadStore.publicServerKey) }
            if let path = change.offlineStorePath { defaults.set(path, forKey: OfflineRoadStore.locationKey) }
            if let path = change.placeStorePath { defaults.set(path, forKey: OfflinePlaceStore.locationKey) }
        }
        let road = defaults.string(forKey: OfflineRoadStore.locationKey) ?? "", place = defaults.string(forKey: OfflinePlaceStore.locationKey) ?? ""
        let (roadSummary, placeSummary) = await Task.detached(priority: .utility) {
            (OfflineMapSettings.roadSummary(chosen: road), OfflineMapSettings.placeSummary(chosen: place))
        }.value
        let areas = try await session?.retainedNetworkSummaries() ?? []
        let totals = OfflineMapTotals(areas)
        let cache = await Task.detached(priority: .utility) { JourneyLocalCaches.size(of: JourneyLocalCaches.roadAccessDirectory) }.value
        return SettingsMaps(offlineSummary: roadSummary.summary, placeSummary: placeSummary,
            offlineStores: roadSummary.choices.map { StoreChoiceValue(path: $0.path, label: $0.label) },
            offlineStorePath: road, placeStorePath: place,
            fetchesFromInternet: defaults.object(forKey: OfflineRoadStore.publicServerKey) as? Bool ?? true,
            areas: areas.map { MapAreaValue(id: $0.id, title: $0.title, importedAt: $0.importedAt, bytes: $0.bytes, size: OfflineMapTotals.megabytes($0.bytes), isAutomatic: $0.isAutomatic) },
            automatic: MapTotalValue(count: totals.automatic.count, bytes: totals.automatic.bytes, line: OfflineMapTotals.line(totals.automatic, unit: "곳")),
            imported: MapTotalValue(count: totals.imported.count, bytes: totals.imported.bytes, line: OfflineMapTotals.line(totals.imported, unit: "개")),
            routeCacheBytes: cache, routeCacheSize: OfflineMapTotals.megabytes(cache))
    }

    /// 자동으로 받은 지역 모두 지우기: every automatic area nothing reviewed or saved uses, and the pieces of the hosted packs kept here.
    private func deleteAutomaticAreas() async throws -> SettingsMaps {
        let session = try openSession()
        guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
        let done = try await session.deleteAutomaticNetworks()
        await Task.detached(priority: .utility) { HostedRoadPackCache.clear(); HostedPlacePackClient.clearKept() }.value
        opened = [:]
        var message = done.deleted > 0 ? String(localized: "\(String(describing: done.deleted))곳의 지도를 지웠습니다.") : ""
        if done.kept > 0 { message += (message.isEmpty ? "" : " ") + String(localized: "\(String(describing: done.kept))개는 남겼습니다.") }
        var result = try await settingsMaps(nil)
        result.message = message.isEmpty ? nil : message
        return result
    }

    /// 사진 읽기 모델 and 결과 미확인 N장.
    private func settingsModels() async throws -> SettingsModels {
        let chosen = UserDefaults.standard.string(forKey: LocalPhotoPlaceJudge.chosenModelKey) ?? ""
        let installed = LocalAIFeature.sceneReading.isOn() ? try? await LocalPhotoPlaceJudge.installedVisionModels() : nil
        var unanswered = 0
        if let session { unanswered = Set(((try? await session.aiRequestOutcomes(feature: .sceneReading)) ?? []).map(\.photoID)).count }
        return SettingsModels(chosen: chosen, defaultModel: LocalPhotoPlaceJudge.defaultModel, installed: installed,
                              notice: LocalAIFeature.sceneReading.isOn() ? LocalAISettingsText.modelNotice(installed: installed, chosen: chosen) : nil, unanswered: unanswered)
    }

    // MARK: 간판 글자로 장소 제안 (`ArchiveStore+SignPlaces`)

    /// The place data signs are matched in: the store file named by TRAILBACKD_PLACE_STORE, else the hosted place pack's chunks already kept.
    static func signPlaceStore() async -> OfflinePlaceStore? {
        if let path = ProcessInfo.processInfo.environment["TRAILBACKD_PLACE_STORE"], !path.isEmpty,
           let store = try? OfflinePlaceStore.open(URL(fileURLWithPath: path)) { return store }
        return await PlaceStoreSource.currentWithin().kept
    }

    private func signValues(_ tripID: UUID) async throws -> [SignPlaceSuggestion] {
        var phases = PhaseTrace("signs.suggestions")
        let session = try openSession()
        let trip = try await loadTrip(tripID, reloading: false)
        phases.step("loadTrip")
        guard !trip.workspace.isHistorical else { return [] }
        defer { phases.step("signPlaceSuggestions") }
        return try await session.signPlaceSuggestions(tripID: tripID).values.sorted { $0.photoID.uuidString < $1.photoID.uuidString }
    }

    /// The places the text in the trip's unplaced photos names: shown as a 제안 행 under the photo, nothing placed until taken.
    private func signSuggestions(_ tripID: UUID) async throws -> SignSuggestionsResult {
        SignSuggestionsResult(suggestions: try await signValues(tripID).map { suggestion in
            SignSuggestionValue(photoID: suggestion.photoID, name: suggestion.match.name, label: suggestion.label, reason: suggestion.reason,
                                latitude: suggestion.match.latitude, longitude: suggestion.match.longitude, radiusMeters: suggestion.match.radiusMeters,
                                blockPhotoIDs: suggestion.block, lodging: suggestion.reading.lodging)
        })
    }

    /// Reads the text in the trip's photos without a trusted place and matches it with the place data, a dozen photos at a time
    /// (`ArchiveStore.startBackgroundSignReading`). Runs only while 사진 장면 읽기 is on; the local model (Ollama) helps when it is running.
    private func startSignReading(_ tripID: UUID) async throws -> JobStarted {
        let trip = try await loadTrip(tripID, reloading: false)
        guard !trip.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 기록은 바꿀 수 없습니다.")) }
        guard LocalAIFeature.sceneReading.isOn() else {
            throw ServiceError(kind: "unsupported", message: String(localized: "사진 장면 읽기를 켜면 사진 속 글자로 장소를 찾을 수 있습니다."))
        }
        guard let store = await Self.signPlaceStore() else {
            throw ServiceError(kind: "resources", message: String(localized: "장소 데이터가 없어 사진 속 글자로 장소를 찾을 수 없습니다. 여행의 경로를 먼저 다시 찾으세요."))
        }
        let days = trip.days
        let model = try? await LocalPhotoPlaceJudge.visionModel()
        return try startWork(activity: String(localized: "로컬 모델로 사진 속 글자를 읽어 장소를 찾는 중"), failureTitle: String(localized: "사진 속 글자로 장소를 찾지 못했습니다")) { session, show, done in
            let lookup = SignPlaceStoreLookup(store)
            let candidates: @Sendable (E7Box) throws -> [SignPlaceCandidate] = { box in
                do { return try lookup.candidates(in: box) }
                catch OfflinePlaceStore.Unavailable.missing {
                    throw ServiceError(kind: "resources", message: String(localized: "장소 데이터를 찾을 수 없어 사진 속 글자로 장소를 찾지 못했습니다. 여행의 경로를 먼저 다시 찾아 장소 데이터를 받으세요."))
                }
            }
            let ocr: @Sendable (UUID, Data) async -> (engine: String, lines: [SignPlaceReading.Line])? = { _, data in
                guard LocalAIFeature.sceneReading.isOn() else { return nil }
                return await SignPlaceReading.recognize(data)
            }
            let pick = model.map { LocalAIAsk.whileOn(.sceneReading, model: $0) }
            var found = 0, plan: SignPlacePlan?, previous: SignPlaceRun?
            while true {
                try Task.checkCancellation()
                if plan == nil { plan = try? await session.signPlacePlan(tripID: tripID) }
                guard let plan else { break }
                show(String(localized: "로컬 모델로 사진 속 글자를 읽어 장소를 찾는 중"), previous.map { Double($0.next) / Double(max(plan.count, 1)) })
                let run = try await session.readSignPlaces(plan: plan, ocr: ocr, pick: pick, days: days, places: store,
                                                           candidates: candidates, batch: 12, after: previous)
                // The model stopped answering: the rest of the text is read and matched without it.
                if run.stalled, previous?.stalled != true { done.status = String(localized: "로컬 모델이 응답하지 않아 사진 속 글자는 모델 없이 맞춰 봅니다") }
                previous = run
                found += run.suggested
                if !run.continues { break }
            }
            if found > 0 {
                done.status = String(localized: "사진 속 글자로 장소 \(String(describing: found))곳을 찾았습니다 · 사진 아래 제안에서 쓸지 정하세요")
            }
            if let plan {
                let waiting = plan.withoutPreview(in: session)
                if waiting > 0 {
                    let note = String(localized: "사진 \(String(describing: waiting))장은 미리보기가 아직 만들어지지 않아 읽지 못했습니다. 방금 가져온 사진은 잠시 뒤 다시 시도하세요.")
                    done.status = done.status.map { $0 + " · " + note } ?? note
                }
            }
        }
    }

    /// The owner takes the place the sign names, for the photo or its whole block: the photos' own place, one undo step (`ArchiveStore.acceptSignPlace`).
    private func acceptSign(_ input: SignAcceptParams) async throws -> EditResult {
        guard let suggestion = try await signValues(input.tripID).first(where: { $0.photoID == input.photoID }) else {
            throw ServiceError.notFound("Sign suggestion of photo \(input.photoID)")
        }
        let ids = input.wholeBlock == true ? suggestion.block : [suggestion.photoID]
        let places = try await openSession().signPlaceSettings(suggestion, photoIDs: ids)
        var result = try await writePlaces(places, name: String(localized: "간판 장소 쓰기"))
        let name = suggestion.match.name
        result = EditResult(status: ids.count > 1
            ? String(localized: "사진 \(String(describing: ids.count))장에 ‘\(String(describing: name))’ 저장 · 원본 GPS와 사진은 그대로 유지")
            : String(localized: "‘\(String(describing: name))’ 저장 · 원본 GPS와 사진은 그대로 유지"), undoToken: result.undoToken)
        return result
    }

    /// [×]: the sign's place is not offered for this photo again; the undo offers it again (`ArchiveStore.dismissSignPlace`).
    private func dismissSign(_ input: SignAcceptParams) async throws -> EditResult {
        guard let suggestion = try await signValues(input.tripID).first(where: { $0.photoID == input.photoID }) else {
            throw ServiceError.notFound("Sign suggestion of photo \(input.photoID)")
        }
        return try await answerSign(tripID: input.tripID, suggestion: suggestion, dismissed: true, name: String(localized: "제안 지우기"))
    }
    private func answerSign(tripID: UUID, suggestion: SignPlaceSuggestion, dismissed: Bool, name: String) async throws -> EditResult {
        let session = try openSession()
        if dismissed { try await session.dismissSignPlace(suggestion) } else { try await session.reopenSignPlace(suggestion) }
        let token = UUID(); undoSteps[token] = (name, .signAnswer(tripID: tripID, suggestion: suggestion, dismissed: dismissed))
        return EditResult(status: nil, undoToken: token)
    }

    // MARK: 새 사진 자동 추가 (the Mac's PhotoWatchCoordinator; approvals live beside this program, never in the portable library)

    private struct WatchApproval: Codable, Equatable { let libraryKey: String; let sourceID: UUID }
    private static var watchFile: URL {
        let base = ProcessInfo.processInfo.environment["TRAILBACKD_STATE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("Trailback", isDirectory: true)
        return base.appendingPathComponent("photo-watch.json")
    }
    private static func watchKey(_ session: LibrarySession) -> String {
        "\(session.manifest.id.uuidString)|\(session.url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping)"
    }
    private static func readApprovals() -> [WatchApproval] {
        guard let data = try? Data(contentsOf: watchFile), data.count <= 4_194_304,
              let values = try? JSONDecoder().decode([WatchApproval].self, from: data), values.count <= 512 else { return [] }
        return values
    }
    private static func writeApprovals(_ values: [WatchApproval]) throws {
        try FileManager.default.createDirectory(at: watchFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ReplaceableFile.write(JSONEncoder().encode(values), to: watchFile)
    }

    private func makeWatcher(_ session: LibrarySession) -> PhotoWatcher {
        let notify = self.notify
        return PhotoWatcher(session: session, isBusy: { [weak self] in await self?.hasJob ?? true },
            arrived: { [weak self] id, report in await self?.watchArrived(id, report) },
            changed: { id, status in
                if let data = try? RPC.encoder.encode(RPC.Notification(method: "sources.watchChanged", params: WatchStatusValue(id, status))) { notify(data) }
            })
    }
    var hasJob: Bool { job != nil }
    private func pauseWatch() { if let watcher { Task { await watcher.foregroundStarted() } } }

    private func restoreWatches(session: LibrarySession, snapshot: LibrarySnapshot) async {
        let key = Self.watchKey(session)
        for approval in Self.readApprovals() where approval.libraryKey == key {
            guard let source = snapshot.sources.first(where: { $0.id == approval.sourceID }) else { continue }
            if watcher == nil { watcher = makeWatcher(session) }
            try? await watcher?.enable(source.id, root: URL(fileURLWithPath: source.resolvedPath, isDirectory: true))
        }
    }

    /// Turns a photo folder's automatic adding on or off. Turning it on is the owner's consent for that folder, kept on this computer.
    private func watchSource(_ input: WatchParams) async throws -> WatchStatusResult {
        let session = try openSession()
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        guard let source = snapshot.sources.first(where: { $0.id == input.sourceID }) else { throw ServiceError.notFound("Source \(input.sourceID)") }
        let key = Self.watchKey(session)
        var approvals = Self.readApprovals().filter { $0.libraryKey != key || $0.sourceID != input.sourceID }
        if input.enabled {
            // The library is one actor: while a job holds it the folder check would wait for the job to end.
            guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
            guard approvals.count < 512 else {
                throw ServiceError(kind: "failed", message: String(localized: "자동 추가할 사진 폴더는 이 컴퓨터에 최대512개까지 저장할 수 있습니다."))
            }
            if watcher == nil { watcher = makeWatcher(session) }
            try await watcher?.enable(source.id, root: URL(fileURLWithPath: source.resolvedPath, isDirectory: true))
            approvals.append(WatchApproval(libraryKey: key, sourceID: input.sourceID))
        } else {
            await watcher?.disable(input.sourceID)
        }
        try Self.writeApprovals(approvals)
        return await watchStatuses()
    }

    private func watchStatuses() async -> WatchStatusResult {
        guard let watcher else { return WatchStatusResult(statuses: []) }
        var values: [WatchStatusValue] = []
        for id in await watcher.watching.sorted(by: { $0.uuidString < $1.uuidString }) { values.append(WatchStatusValue(id, await watcher.status(id))) }
        return WatchStatusResult(statuses: values)
    }

    /// 자동 추가 결과 보기: the last report of a folder, as an import's report.
    private func watchReport(_ input: SourceParams) async throws -> ImportSummary {
        guard let report = await watcher?.report(input.sourceID) else { throw ServiceError.notFound("Report of \(input.sourceID)") }
        return await finishImport(report)
    }

    /// New photos arrived by themselves (`ArchiveStore.joinArrivedPhotosToOpenTrip` and the snapshot refresh): the library is read
    /// again, the photos join the trip the owner has open, and the screen is told.
    private func watchArrived(_ id: UUID, _ report: ImportReport) async {
        guard let session else { return }
        snapshot = try? await session.snapshot(); opened = [:]; editorCatalog = nil; browsing = nil
        var event = PhotosArrived(sourceID: id, added: report.imported, summary: PhotoImportText.summary(report))
        if let tripID = shownTripID, let trip = try? await loadTrip(tripID, reloading: true), !trip.workspace.isHistorical,
           let saved = try? await session.joinArrivedPhotos(Set(report.addedPhotoIDs), toTrip: tripID) {
            let joined = Set(saved.trip.photoIDs).intersection(report.addedPhotoIDs).count
            opened[tripID] = nil
            event.joinedTripID = tripID; event.joined = joined
            event.status = String(localized: "새 \(String(describing: AppLanguage.photos(joined, prefixed: true)))을 이 여행에 더했습니다")
        }
        if let data = try? RPC.encoder.encode(RPC.Notification(method: "photos.arrived", params: event)) { notify(data) }
    }

    /// The check behind a deferred open found the library damaged: close it unless another one was opened meanwhile.
    func libraryFailedCheck(_ checked: LibrarySession, path: String) {
        guard let session, session === checked else { return }
        closeLibrary()
        struct Damaged: Encodable { var path: String }
        if let data = try? RPC.encoder.encode(RPC.Notification(method: "library.damaged", params: Damaged(path: path))) { notify(data) }
    }

    private func closeLibrary() {
        if let session { Task { await session.releaseOpenTripCaches() } }
        roadAreaIndex?.cancel(); roadAreaIndex = nil; libraryCheck = nil
        bookJob?.task.cancel(); bookJob = nil; bookMaps = [:]; books = [:]
        if let watcher { Task { await watcher.stop() } }; watcher = nil; shownTripID = nil
        session = nil; snapshot = nil; opened = [:]; quickOpens.values.forEach { $0.load?.cancel() }; quickOpens = [:]; fullLoads.values.forEach { $0.task.cancel() }; fullLoads = [:]; linesOwed = nil; mapCameras = [:]; searchTrips = [:]; editorCatalog = nil; areaNames = nil
    }

    /// The library read now, with its photos' shown times.
    func currentSnapshot(refreshing: Bool) async throws -> (snapshot: LibrarySnapshot, display: PhotoCaptureDisplayIndex) {
        let session = try openSession()
        if refreshing || snapshot == nil { snapshot = try await session.snapshot() }
        guard let snapshot else { throw ServiceError.noLibrary }
        if let browsing { return (snapshot, browsing) }
        let display = PhotoCaptureDisplayIndex(photos: snapshot.photos, clockRevisions: snapshot.temporal.clockRevisions)
        browsing = display
        return (snapshot, display)
    }

    /// The library's heading and photo folders, as the Mac app's sidebar and 모든 사진 show them.
    private func librarySummary(refreshing: Bool) async throws -> LibrarySummaryResult {
        let (snapshot, display) = try await currentSnapshot(refreshing: refreshing || !snapshotMayBeReused)
        let shown = PhotoBrowsing.shown(snapshot.photos, relationships: snapshot.relationships, display: display, groupsRAWCompanions: true)
        let words = PhotoBrowsing.summary(photos: shown.count, files: snapshot.photos.count)
        let counts = Dictionary(grouping: snapshot.photos, by: \.sourceID).mapValues(\.count)
        return LibrarySummaryResult(title: snapshot.manifest.title.composed, line: words.line, help: words.help, photoCount: shown.count,
            changedPhotoCount: snapshot.changedPhotoIDs.count, unavailablePhotoCount: snapshot.unavailablePhotoIDs.count,
            sources: snapshot.sources.map { source in
                LibrarySource(id: source.id, name: source.record.name.composed, path: Self.nativePath(source.resolvedPath), isAvailable: source.isAvailable,
                              photoCount: counts[source.id] ?? 0)
            })
    }

    /// 모든 사진, a folder's photos or a day's, by day, as the Mac app's photo browser lists them
    /// (`PhotoBrowsing`): the same filter, order, RAW+JPEG pairs and day headings.
    private func photoDays(_ input: PhotoDaysParams) async throws -> PhotoDaysResult {
        let phaseStart = DispatchTime.now().uptimeNanoseconds
        var phaseAt = phaseStart
        func phase(_ name: String) {
            guard ProcessInfo.processInfo.environment["TRAILBACK_RPC_TRACE"] == "1" else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            FileHandle.standardError.write(Data("photos.days \(name) \(Int((Double(now - phaseAt) / 1e6).rounded())) ms\n".utf8)); phaseAt = now
        }
        let (snapshot, display) = try await currentSnapshot(refreshing: false)
        phase("snapshot")
        let navigation = input.sourceID.map { "source:" + $0.uuidString } ?? "all"
        let dateMode: PhotoDateMode = input.day != nil ? .day : input.month != nil ? .month : .all
        let dayKey = input.day ?? input.month.map { $0 + "-01" }
        let search = input.search ?? ""
        let semanticByPhoto = Dictionary((input.semanticMatches ?? []).map { ($0.photoID, $0.reviewID) }, uniquingKeysWith: { first, _ in first })
        let scope = PhotoBrowsing.Scope(importSelection: input.photoIDs.map(Set.init), navigation: navigation, dateMode: dateMode,
                                        calendarDayKey: dayKey, display: display)
        let filtered = PhotoBrowsing.filtered(snapshot.photos, scope: scope, search: input.search ?? "", subjects: snapshot.subjectsByPhoto,
                                              contentIndex: snapshot.photoContentIndex,
                                              semanticMatches: Set(semanticByPhoto.keys))
        phase("filtered")
        let shown = PhotoBrowsing.shown(filtered, relationships: snapshot.relationships, display: display,
                                        groupsRAWCompanions: input.groupsRAWCompanions ?? true)
        phase("shown")
        let words = PhotoBrowsing.summary(photos: shown.count, files: filtered.count)
        // The trip that holds a photo: the first listed (`ArchiveStore.tripID(containing:)`).
        var trips: [UUID: UUID] = [:]
        for revision in snapshot.trips.trips { for id in revision.trip.photoIDs where trips[id] == nil { trips[id] = revision.trip.id } }
        let library = session?.url
        // Which thumbnails exist: the folder is listed once, not asked about for each of thousands of photos (a stat each).
        let stored: Set<String>? = library.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.appendingPathComponent("Thumbnails", isDirectory: true).path) }.map(Set.init)
        phase("trips+thumbs")
        let grouped = PhotoBrowsing.days(shown, display: display)
        phase("grouped")
        // The thumbnails folder's path, built once.
        let libraryThumbnails = (library?.appendingPathComponent("Thumbnails", isDirectory: true).path ?? "") + "/"
        let days = grouped.map { day in
            BrowsedDay(id: day.id, title: day.title, photoCount: day.photos.count, photos: day.photos.map { photo in
                let value = display.value(for: photo.id)
                let name = photo.id.uuidString + ".jpg"
                let duplicates = snapshot.relationships.duplicateCount(for: photo.id)
                let hasThumbnail = library != nil && (stored?.contains(name) ?? FileManager.default.fileExists(atPath: libraryThumbnails + name))
                return BrowsedPhoto(photoID: photo.id, filename: photo.filename.composed, relativePath: photo.relativePath,
                    localTimestamp: value?.localTimestamp, timeBasis: Self.basis(value?.basis), timeNote: PhotoBrowsing.timeNote(value?.basis),
                    thumbPath: hasThumbnail ? Self.nativePath(libraryThumbnails + name) : nil,
                    missing: snapshot.unavailablePhotoIDs.contains(photo.id), changed: snapshot.changedPhotoIDs.contains(photo.id),
                    companionCount: snapshot.relationships.companionIDs(for: photo.id).count,
                    duplicateCount: duplicates,
                    duplicateNote: PhotoBrowsing.duplicateNote(duplicates),
                    tripID: trips[photo.id],
                    contentMatch: search.isEmpty ? nil : Self.contentMatch(for: photo, search: search, index: snapshot.photoContentIndex, semantic: semanticByPhoto))
            })
        }
        phase("built")
        return PhotoDaysResult(line: words.line, help: words.help, days: days)
    }

    /// `ArchiveStore.contentOnlySearchMatch` and the tile's two lines: the description's own words, or a 뜻 match on the same review.
    private static func contentMatch(for photo: PhotoRecord, search: String, index: PhotoContentIndex, semantic: [UUID: UUID]) -> ContentMatch? {
        guard !search.isEmpty, !photo.relativePath.localizedStandardContains(search),
              photo.metadata.camera?.localizedStandardContains(search) != true,
              let document = index.document(for: photo.id),
              document.matches(search) || semantic[photo.id] == document.reviewID else { return nil }
        return ContentMatch(excerpt: document.excerpt(matching: search), semanticOnly: !document.matches(search))
    }

    private static func basis(_ basis: PhotoCaptureDisplay.Basis?) -> String {
        switch basis {
        case .embedded: "recorded"
        case .clockCorrected: "clockCorrected"
        case .humanReported: "humanReported"
        case .inferred: "inferred"
        case .unknown, nil: "unknown"
        }
    }

    // MARK: Photo folders

    /// Starts reading photos as the Mac app's 사진 폴더 추가 and 새 사진 가져오기 do: one task at a time, its
    /// progress sent as job.progress and its end as job.done, with the Mac's words.
    private func startImport(activity: String,
                             _ work: @escaping @Sendable (LibrarySession, @escaping @Sendable (PhotoImportProgress) async -> Void) async throws -> ImportReport) throws -> JobStarted {
        let session = try openSession()
        guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
        pauseWatch()
        let id = UUID()
        let notify = self.notify
        @Sendable func send<P: Encodable & Sendable>(_ method: String, _ params: P) {
            if let data = try? RPC.encoder.encode(RPC.Notification(method: method, params: params)) { notify(data) }
        }
        send("job.progress", JobProgress(jobID: id, activity: activity, help: nil, fraction: nil, canCancel: true))
        let task = Task {
            var done: JobDone
            do {
                let report = try await work(session) { update in
                    let shown = PhotoImportText.progress(update)
                    send("job.progress", JobProgress(jobID: id, activity: shown.activity, help: nil, fraction: shown.fraction, canCancel: true))
                }
                done = JobDone(jobID: id, outcome: "done", status: PhotoImportText.summary(report), failure: nil, report: nil)
                done.report = await self.finishImport(report)
            } catch is CancellationError {
                done = JobDone(jobID: id, outcome: "cancelled", status: PhotoImportText.cancelled, failure: nil, report: nil)
            } catch {
                let text = OwnerErrorText(error)
                // The owner's text is short; the log keeps the error itself (trailbackd.log) so a failure can be traced.
                FileHandle.standardError.write(Data("import job failed: \(error)\n".utf8))
                done = JobDone(jobID: id, outcome: "failed", status: text.message, failure: JobFailure(message: text.message,
                               suggestion: text.suggestion.isEmpty ? nil : text.suggestion,
                               technical: text.technical, recovery: OwnerErrorWords.recovery(text.recovery)), report: nil)
            }
            await self.endJob(id)
            send("job.done", done)
        }
        job = (id, task)
        return JobStarted(jobID: id)
    }

    /// 경로 다시 찾기 for the whole trip, as a job with the Mac's step lines, in the order and with the calls of the
    /// Mac's whole-trip run (`ArchiveStore.analyzeSelectedTrip`): the moves, the map areas the trip lacks, the
    /// roads, received photos, the owner's roads, whole journeys, train lines and bus names, place names and
    /// airports, landmarks. Photo scenes are not read: no local model runs here.
    /// `sendsToPublicServer`: the owner agreed to send this run's area boxes to the public map server (the
    /// Mac asks first when neither an offline map nor the hosted road pack is there; `trip.analyze` answers
    /// `asksBeforeSending` in its result for the UI to ask the same).
    private func startAnalysis(_ input: AnalyzeParams) async throws -> JobStarted {
        let tripID = input.tripID
        let session = try openSession()
        guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        guard let trip = snapshot.trips.trips.first(where: { $0.trip.id == tripID })?.trip else { throw ServiceError.notFound("Trip \(tripID)") }
        // The road and place sources are known before the first line, so the count of steps holds through the run.
        let roads = await OpenStreetMapAreaSource.currentWithin()
        let sends = input.sendsToPublicServer ?? false
        if roads.asksBeforeSending, input.sendsToPublicServer == nil {
            return JobStarted(jobID: nil, asksBeforeSending: true)
        }
        // 보내지 않고 경로 찾기: the owner just said no to the public server, so the run does not offer it again.
        if input.sendsToPublicServer == false { mapDataOfferedTripIDs.insert(tripID) }
        let source = (sends ? roads : roads.holdingPublicServerWhileBlocked()).forRun(ownerAgreedToSend: sends)
        var scope = RouteScope()
        if let dayID = input.day { scope.day = try self.day(dayID, of: try await loadTrip(tripID, reloading: false)) }
        else if let ids = input.photoIDs, !ids.isEmpty { scope.photoIDs = Set(ids) }
        return try startRoutePass(session: session, tripID: tripID, title: trip.title, scope: scope, roads: source)
    }

    /// What one route calculation covers, as the Mac's `analyzeSelectedTrip(day:photoIDs:…)` takes it: the whole
    /// trip, one day, some photos' moves (`photoIDs`, after an edit of their place or time; `previousTimes` the
    /// times a retime moved them from), or the moves without a road on some days (`unroutedOn`, after photos were
    /// taken out or put back; `keepsAirports` false when an edit put a position on the map).
    struct RouteScope: Sendable {
        var day: TripRecallDay?
        var photoIDs: Set<UUID> = []
        var previousTimes: [Date] = []
        var unroutedOn: [TripRecallDay] = []
        var keepsAirports = true
        var wholeTrip: Bool { day == nil && photoIDs.isEmpty && unroutedOn.isEmpty }
    }

    /// Starts one route calculation as a job (`job.progress` lines, then `job.done` with the Mac's status line).
    private func startRoutePass(session: LibrarySession, tripID: UUID, title: String?, scope: RouteScope,
                                roads source: OpenStreetMapAreaSource) throws -> JobStarted {
        guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
        // 사진 장면 읽기: the local model (Ollama) reads the photos at either end of every move, as on the Mac, only
        // with the switch on (`settings.setLocalAI`) and without memory pressure.
        let readsScenes = Self.mayReadScenesNow
        let steps = RouteCalculationSteps(scope: !scope.photoIDs.isEmpty ? .photo : scope.day != nil || !scope.unroutedOn.isEmpty ? .day : .wholeTrip,
                                          trip: title, readsScenes: readsScenes)
        let id = UUID(), notify = self.notify
        @Sendable func send<P: Encodable & Sendable>(_ method: String, _ params: P) {
            if let data = try? RPC.encoder.encode(RPC.Notification(method: method, params: params)) { notify(data) }
        }
        @Sendable func show(_ steps: RouteCalculationSteps, _ step: RouteCalculationSteps.Step, doing: String? = nil, done: Int? = nil, total: Int? = nil) {
            let fraction = total.flatMap { total in done.map { total > 0 ? min(1, Double($0) / Double(total)) : 0 } }
            Breadcrumb.shared.step("route \(step)", progress: "\(done ?? -1)/\(total ?? -1)")
            send("job.progress", JobProgress(jobID: id, activity: steps.line(step, doing: doing, done: done, total: total),
                                             help: nil, fraction: fraction, canCancel: true))
        }
        if scope.wholeTrip { show(steps, .analysis) }
        let task = Task {
            var done: JobDone
            do {
                let placeSource = await Self.routePlaceSource()
                done = JobDone(jobID: id, outcome: "done", status: try await self.runAnalysis(session: session, tripID: tripID,
                    scope: scope, steps: steps, roads: source, places: placeSource, readsScenes: readsScenes, show: show), failure: nil, report: nil)
                done.offersMapData = await self.takeMapDataOffer(tripID) ? true : nil
            } catch is CancellationError {
                done = JobDone(jobID: id, outcome: "cancelled", status: String(localized: "경로 찾기를 멈췄습니다 · 다시 누르면 남은 이동만 찾습니다"),
                               failure: nil, report: nil)
            } catch {
                let text = OwnerErrorText(error)
                FileHandle.standardError.write(Data("route job failed: \(error); database: \(LastDatabaseFailure.take() ?? "none")\n".utf8))
                done = JobDone(jobID: id, outcome: "failed", status: text.message, failure: JobFailure(message: text.message,
                               suggestion: text.suggestion.isEmpty ? nil : text.suggestion,
                               technical: text.technical, recovery: OwnerErrorWords.recovery(text.recovery)), report: nil)
            }
            await self.endJob(id)
            send("job.done", done)
        }
        job = (id, task)
        return JobStarted(jobID: id)
    }

    /// The place data route runs read: the store file named by TRAILBACKD_PLACE_STORE, else the hosted place pack.
    static func routePlaceSource() async -> PlaceStoreSource {
        if let path = ProcessInfo.processInfo.environment["TRAILBACKD_PLACE_STORE"], !path.isEmpty,
           let store = try? OfflinePlaceStore.open(URL(fileURLWithPath: path)) {
            return PlaceStoreSource(store: store)
        }
        return await PlaceStoreSource.currentWithin()
    }

    /// The steps of the Mac's route calculation (`ArchiveStore.analyzeSelectedTrip`, and its `refine`), in its order and
    /// with its calls, for the whole trip or a part of it; the status line it ends on. A part's road steps that cannot
    /// run leave their moves as faint 미확인 connections without an error, as on the Mac.
    private func runAnalysis(session: LibrarySession, tripID id: UUID, scope: RouteScope, steps: RouteCalculationSteps, roads source: OpenStreetMapAreaSource,
                             places placeSource: PlaceStoreSource, readsScenes: Bool,
                             show: @escaping @Sendable (RouteCalculationSteps, RouteCalculationSteps.Step, String?, Int?, Int?) -> Void) async throws -> String {
        var steps = steps
        var phases = PhaseTrace("analyze")
        let wholeTrip = scope.wholeTrip, day = scope.day, photoIDs = scope.photoIDs, unroutedOn = scope.unroutedOn
        if wholeTrip {
            // Photos imported before the positioning error was kept get it now, so a rough guess is not routed.
            Breadcrumb.shared.step("analysis: gps accuracy", progress: "")
            _ = try await session.recoverPhotoGPSAccuracy(tripID: id)
            // In-flight screens in cabin photos say when a clock still showed the departure's zone.
            Breadcrumb.shared.step("analysis: flight screens", progress: "")
            _ = try? await session.readFlightScreens(tripID: id)
            // GPS times are UTC: they settle the clocks of photos that carry no time zone.
            Breadcrumb.shared.step("analysis: assume zone", progress: "")
            _ = try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: id)
            phases.step("before the analysis (gps accuracy, flight screens, zones)")
        }
        try Task.checkCancellation()
        let current = try await session.tripWorkspace(tripID: id)
        // The analysis this calculation started on, and the one it works out itself: the train and airport steps look
        // at the changed days only while the trip's last whole pass covers them (`TripWidePass`).
        let startedOn = current.analysis?.id
        var ownAnalysis: UUID?
        if wholeTrip || current.analysis == nil || current.isAnalysisStale {
            show(steps, .analysis, nil, nil, nil)
            Breadcrumb.shared.step("analysis: analyzeTrip", progress: "")
            ownAnalysis = try await session.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections,
                // Some photos' edit keeps every road but the moves into and out of those photos; photos taken out or
                // put back keep every road whose move is unchanged.
                preservingUnchangedRoadsOutside: photoIDs.isEmpty ? day : nil, groupCoincidentPhotos: false,
                recalculatingPhotos: photoIDs, carryingUnchangedRoads: !unroutedOn.isEmpty).id
            phases.step("analyzeTrip")
        } else { steps.skip(.analysis) }
        Breadcrumb.shared.step("analysis: snapshot after analysis", progress: "")
        snapshot = try? await session.snapshot(); opened[id] = nil
        phases.step("snapshot after analysis")
        do {
            return try await refine(session: session, tripID: id, scope: scope, steps: steps, startedOn: startedOn, ownAnalysis: ownAnalysis,
                                    roads: source, places: placeSource, readsScenes: readsScenes, show: show)
        } catch is CancellationError { throw CancellationError() }
        catch where !wholeTrip {
            // A day or some photos: the new analysis already stands; the map shows what was found.
            return Self.partStatus(scope)
        }
    }

    // MARK: Photo time and place (the Mac's in-place edits and the inspector's 이전 고친 기록)

    /// 시간 바꾸기 for one photo (`ArchiveStore.changeCaptureTime`): the typed time becomes the photo's own reported time, read in `zone`.
    private func setPhotoTime(_ input: PhotoTimeParams) async throws -> EditResult {
        // 이 시각으로 맞추기 (RecallPhotoPlacementRow): the Mac saves an estimate through `setCaptureTimes`, with no questions about the neighbours.
        if input.estimated == true {
            return try await writeClocks([input.photoID: ClockParameters(timeZoneID: input.zone, estimatedCaptureTime: input.time)],
                                         name: String(localized: "시간 바꾸기"), replaying: false)
        }
        let before = try await timeChangeStart(input.tripID, [input.photoID])
        let old = before?.trip.workspace.photos.first { $0.id == input.photoID }?.time
        var result = try await writeClocks([input.photoID: ClockParameters(timeZoneID: input.zone, reportedCaptureTime: input.time)],
                                           name: String(localized: "시간 바꾸기"), replaying: false)
        if let before {
            try await followTimeChange(of: [input.photoID], by: old.map { input.time.timeIntervalSince($0) } ?? 0, start: before,
                                       plainShift: old != nil && before.cameraTime.contains(input.photoID), into: &result)
        }
        return result
    }

    /// What a time edit's questions need from before the write (`ArchiveStore.changeCaptureTime`): the open trip, its day
    /// of the first photo, the photos' kinds of place and which of them still have the camera's own time.
    struct TimeChangeStart { let trip: OpenTrip; let oldDay: Int?; let places: [UUID: TimeChangeFollowUps.PlaceKind]; let cameraTime: Set<UUID> }
    private func timeChangeStart(_ tripID: UUID?, _ ids: [UUID]) async throws -> TimeChangeStart? {
        guard let tripID else { return nil }
        let trip = try await loadTrip(tripID, reloading: false)
        guard !trip.workspace.isHistorical else { return nil }
        let first = ids.first.flatMap { id in trip.workspace.photos.first { $0.id == id }?.time }
        return TimeChangeStart(trip: trip, oldDay: first.flatMap { time in trip.days.first { $0.contains(time) }?.number },
                               places: TimeChangeFollowUps.placeKinds(ids, workspace: trip.workspace),
                               cameraTime: try await cameraTimePhotos(trip))
    }
    /// The trip's photos whose time is still their camera's (`ArchiveStore.isCameraTime`).
    func cameraTimePhotos(_ trip: OpenTrip) async throws -> Set<UUID> {
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        let ids = Set(trip.workspace.photos.map(\.id))
        let index = PhotoCaptureDisplayIndex(photos: snapshot.photos.filter { ids.contains($0.id) }, clockRevisions: snapshot.temporal.clockRevisions)
        return Set(ids.filter { id in
            let basis = index.value(for: id)?.basis
            return basis == .embedded || basis == .clockCorrected
        })
    }

    /// After a time change (`ArchiveStore.followTimeChange`): the questions about the photos' place and about the same
    /// camera's other photos, and the day they moved to when it is another.
    func followTimeChange(of ids: [UUID], by delta: TimeInterval, start: TimeChangeStart, plainShift: Bool,
                                  placeQuestion: String = TimeChangeFollowUps.placeQuestion, into result: inout EditResult) async throws {
        guard let first = ids.first else { return }
        var phases = PhaseTrace("followTimeChange")
        let tripID = start.trip.workspace.revision.trip.id
        let trip = try await loadTrip(tripID, reloading: true)
        phases.step("loadTrip(reload)")
        defer { phases.step("asks") }
        let moved = Set(ids)
        let moments = trip.workspace.photos.filter { moved.contains($0.id) }
        var asked: [FollowUpInfo] = []
        func ask(_ site: UUID, _ question: String, accept: String, decline: String, recommends: Bool, _ action: FollowUpAction) {
            let info = FollowUpInfo(id: UUID(), tripID: tripID, photoID: site, question: question,
                                    acceptTitle: accept, declineTitle: decline, recommendsAccept: recommends)
            followUps[info.id] = (info, action)
            asked.append(info)
        }
        let away = trip.placements.impossible.union(trip.tray).union(trip.choices.filter { $0.value == .hidden }.keys)
        let estimates = trip.placements.estimates
        if let place = TimeChangeFollowUps.placeAsk(for: moments, places: start.places, days: trip.days,
                points: { TimeChangeFollowUps.slotPoints(on: $0, workspace: trip.workspace, excluding: $1, away: away, estimates: estimates) },
                estimates: estimates, question: placeQuestion) {
            ask(place.site, place.question, accept: String(localized: "맞추기"), decline: String(localized: "그대로"),
                recommends: place.recommendsAccept, .places(place.places, name: "위치 맞추기"))
        }
        if plainShift {
            let (snapshot, _) = try await currentSnapshot(refreshing: false)
            let records = snapshot.photosByID
            if let camera = TimeChangeFollowUps.cameraAsk(moved: moved, site: first, by: delta, workspace: trip.workspace,
                    record: { records[$0] }, isCameraTime: { start.cameraTime.contains($0) }, clocks: snapshot.temporal) {
                ask(first, camera.question, accept: camera.acceptTitle, decline: camera.declineTitle, recommends: true,
                    .clocks(camera.settings, name: "같은 카메라 시간 바꾸기"))
            }
        }
        if start.oldDay != nil, let time = moments.first(where: { $0.id == first })?.time,
           let day = trip.days.first(where: { $0.contains(time) }), day.number != start.oldDay {
            result.notice = String(localized: "\(String(describing: day.number))일차로 옮겨졌습니다")
        }
        if !asked.isEmpty { result.followUps = asked }
    }
    /// 카메라 시계의 시간대 (`ArchiveStore.changeClockZone`): the photo's camera clock read in the zone, then the same camera's other photos are asked.
    private func setClockZone(_ input: PhotoClockZoneParams) async throws -> EditResult {
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        guard let record = snapshot.photos.first(where: { $0.id == input.photoID }) else { throw ServiceError.notFound("Photo \(input.photoID)") }
        let repeated: ClockParameters.RepeatedTime?
        if let word = input.repeatedTime {
            guard let value = ClockParameters.RepeatedTime(rawValue: word) else { throw ServiceError.invalidParams("repeatedTime: \(word)") }
            repeated = value
        } else { repeated = nil }
        let current = snapshot.temporal.clockParameters(for: record.id)
        if TimeChangeFollowUps.keepsZone(current: current, zoneID: input.timeZoneID, repeated: repeated) { return EditResult(status: nil, undoToken: nil) }
        guard let next = TimeChangeFollowUps.zonedClock(of: record, current: current, zoneID: input.timeZoneID, repeated: repeated) else {
            throw ServiceError(kind: "failed", message: String(localized: "이 시간대로는 사진의 촬영 시각을 읽을 수 없습니다. 다른 시간대를 고르세요."))
        }
        var result = try await writeClocks([record.id: next], name: String(localized: "시간대 바꾸기"), replaying: false)
        var inTrip: Set<UUID>?
        if let tripID = input.tripID {
            let trip = try await loadTrip(tripID, reloading: false)
            if !trip.workspace.isHistorical { inTrip = Set(trip.workspace.photos.map(\.id)) }
        }
        let (fresh, _) = try await currentSnapshot(refreshing: false)
        if let ask = TimeChangeFollowUps.cameraZoneAsk(record: record, zoneID: input.timeZoneID, repeated: next.repeatedTime,
                                                       photos: fresh.photos, tripPhotoIDs: inTrip, clocks: fresh.temporal) {
            let info = FollowUpInfo(id: UUID(), tripID: input.tripID, photoID: record.id, question: ask.question,
                                    acceptTitle: ask.acceptTitle, declineTitle: ask.declineTitle, recommendsAccept: true)
            followUps[info.id] = (info, .clocks(ask.settings, name: "같은 카메라 시간대 바꾸기"))
            result.followUps = [info]
        }
        return result
    }

    /// The choices of 카메라 시계의 시간대 (`PhotoClockZoneSection`): the zones the trip suggests, then every other.
    private func clockZones(_ input: PhotoClockZonesParams) async throws -> PhotoClockZones {
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        guard let photo = snapshot.photos.first(where: { $0.id == input.photoID }) else { throw ServiceError.notFound("Photo \(input.photoID)") }
        let parameters = snapshot.temporal.clockParameters(for: photo.id)
        let embedded = photo.metadata.timezoneOffset.map { String(localized: "사진에 기록된 시간대 (\(String(describing: $0)))") } ?? String(localized: "사진에 기록된 시간대")
        // A photo without a camera time has no clock to read in a zone.
        guard photo.metadata.capturedAt != nil, parameters?.reportedCaptureTime == nil, parameters?.estimatedCaptureTime == nil else {
            return PhotoClockZones(available: false, current: parameters?.timeZoneID, embeddedLabel: embedded, likely: [], others: [])
        }
        var likely = [String]()
        if let tripID = input.tripID {
            let open = try await loadTrip(tripID, reloading: false)
            if open.workspace.revision.trip.photoIDs.contains(photo.id) {
                likely.append(open.workspace.revision.trip.timeZoneID)
                likely += [parameters?.timeZoneID].compactMap { $0 }
                likely += open.days.compactMap(\.localTimeZoneID)
                likely += open.days.flatMap(\.transitions).flatMap { [$0.fromTimeZoneID, $0.toTimeZoneID] }
            }
        }
        if likely.isEmpty { likely = [parameters?.timeZoneID].compactMap { $0 } }
        likely.append(TimeZone.current.identifier)
        let time = (try? CameraClock.resolve(photo.metadata, parameters: parameters))?.corrected ?? Date()
        let choices = PhotoInfoText.zoneChoices(likely: likely, at: time)
        func named(_ ids: [String]) -> [ClockZoneChoice] { ids.map { ClockZoneChoice(id: $0, name: PhotoInfoText.zoneName($0, at: time)) } }
        return PhotoClockZones(available: true, current: parameters?.timeZoneID, embeddedLabel: embedded, likely: named(choices.likely), others: named(choices.others))
    }

    /// A group's new start (`ArchiveStore.shiftCaptureTimes`): every photo moves by the same amount, keeping its kind of time.
    private func shiftPhotoTimes(_ input: PhotoShiftParams) async throws -> EditResult {
        var phases = PhaseTrace("photo.shiftTimes")
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        let settings = Dictionary(uniqueKeysWithValues: input.photoIDs.map { id in
            (id, Optional(ClockParameters.shifted(snapshot.temporal.clockParameters(for: id), by: input.seconds)))
        })
        let before = input.seconds == 0 ? nil : try await timeChangeStart(input.tripID, input.photoIDs)
        phases.step("timeChangeStart")
        var result = try await writeClocks(settings, name: String(localized: "시간 바꾸기"), replaying: false)
        phases.step("writeClocks")
        defer { phases.step("followTimeChange") }
        if let before {
            try await followTimeChange(of: input.photoIDs, by: input.seconds, start: before,
                                       plainShift: input.photoIDs.allSatisfy(before.cameraTime.contains), into: &result)
        }
        return result
    }
    /// 위치 옮기기 (`ArchiveStore.movePhotosOnMap` / `setPhotoPlaces`): each photo to its place, or back to its own GPS or the app's estimate (no place).
    private func setPhotoPlaces(_ input: PhotoPlacesParams) async throws -> EditResult {
        var settings: [UUID: PhotoPlaceSetting] = [:]
        for place in input.places {
            guard let latitude = place.latitude, let longitude = place.longitude else { settings[place.photoID] = .recorded; continue }
            let coordinate = try GeoCoordinate(latitude: latitude, longitude: longitude)
            let anchor = try ManualPhotoAnchor(placeName: place.placeName ?? "", coordinate: coordinate, radiusMeters: nil,
                reason: place.reason ?? "지도에서 옮긴 위치", originalSHA256: nil, estimated: place.estimated ?? false)
            settings[place.photoID] = PhotoPlaceSetting(anchor: anchor)
        }
        return try await writePlaces(settings, name: input.name ?? String(localized: "위치 옮기기"))
    }
    /// 이 시간으로 되돌리기 (`ArchiveStore.restoreClock`): an earlier clock record saved again as a new one.
    private func restoreClock(_ revisionID: UUID) async throws -> EditResult {
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        guard let revision = snapshot.temporal.clockRevisions.first(where: { $0.id == revisionID }) else { throw ServiceError.notFound("Clock revision \(revisionID)") }
        let session = try openSession()
        let before = try await tripPhotoTimes([revision.photoID])
        // A set-aside placeholder time keeps its reason, so the photo is the placeholder rule's again and can be estimated.
        let setAside = revision.parameters?.setsRecordedTimeAside == true
        _ = try await session.correctClock(photoIDs: [revision.photoID], parameters: revision.parameters,
            reason: setAside ? revision.reason : "이전 시간으로 되돌림\n\(revision.id.uuidString)")
        self.snapshot = try? await session.snapshot(); opened = [:]
        await scheduleEditRecalculation(retimed: [revision.photoID], replaced: [], previousTimes: before)
        return EditResult(status: String(localized: "\(String(describing: AppLanguage.photos(1, prefixed: true)))의 시간을 고쳤습니다"), undoToken: nil)
    }
    /// 이 위치로 되돌리기 (the inspector's button): the place of that record set again, as one undo step "위치 되돌리기".
    private func restoreLocation(_ revisionID: UUID) async throws -> EditResult {
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        guard let revision = snapshot.temporal.locationRevisions.first(where: { $0.id == revisionID }),
              let anchor = revision.manualAnchor else { throw ServiceError.notFound("Location revision \(revisionID)") }
        return try await writePlaces([revision.photoID: PhotoPlaceSetting(anchor: anchor)], name: String(localized: "위치 되돌리기"))
    }
    /// 사진의 GPS 위치로 되돌리기 (`ArchiveStore.restoreEmbeddedGPS`).
    private func restoreGPS(_ photoID: UUID) async throws -> EditResult {
        let session = try openSession()
        try await session.restoreEmbeddedLocation(photoID: photoID)
        snapshot = try? await session.snapshot(); opened = [:]
        await scheduleEditRecalculation(retimed: [], replaced: [photoID], previousTimes: [])
        return EditResult(status: String(localized: "사진의 GPS 위치로 되돌렸습니다"), undoToken: nil)
    }
    /// ⌘Z of an in-place edit: what it replaced is written back, and its token gives the redo.
    private func undoEdit(_ token: UUID) async throws -> EditResult {
        guard let (name, step) = undoSteps.removeValue(forKey: token) else { throw ServiceError.notFound("Undo step \(token)") }
        do { return try await replayUndo(name, step) } catch let error as ServiceError where error.kind == "busy" {
            // Refused before anything was written (another job holds the library): the step stays for the next try.
            if undoSteps[token] == nil { undoSteps[token] = (name, step) }
            throw error
        }
    }
    private func replayUndo(_ name: String, _ step: EditStep) async throws -> EditResult {
        switch step {
        case .clocks(let settings): return try await writeClocks(settings, name: name, replaying: true)
        case .places(let settings): return try await writePlaces(settings, name: name)
        case .signAnswer(let tripID, let suggestion, let dismissed):
            return try await answerSign(tripID: tripID, suggestion: suggestion, dismissed: !dismissed, name: name)
        case .hopParts(let parts, let putBack):
            return try await applyHopParts(parts, putBack: putBack)
        case .membership(let tripID, let removing, let adding, let journals, let roadsFrom):
            return try await changeMembership(tripID: tripID, removing: removing, adding: adding, journals: journals, roadsFrom: roadsFrom)
        case .dayModes(let tripID, let dayID, let modes):
            return try await setDayUnusedModes(modes, tripID: tripID, dayID: dayID, name: name)
        case .placeStops(let tripID, let revisions):
            return try await commitPlaceStops(tripID: tripID, revisions: revisions, before: Dictionary(
                uniqueKeysWithValues: TripPlaceStop.latest(try await openSession().tripPlaceStopRevisions(tripID: tripID)).map { ($0.id, $0) }), name: name)
        case .estimate(let input):
            return try await decideReceivedPhoto(input)
        case .placement(let tripID, let photoID, let choice):
            return try await choosePlacement(.init(tripID: tripID, photoID: photoID, choice: choice?.rawValue ?? "estimate", previous: nil))
        case .hidden(let tripID, let photoIDs, let hidden):
            return try await hidePhotos(tripID: tripID, ids: photoIDs, hidden: hidden)
        case .moveJoin(let tripID, let chainID, let putBack):
            let session = try openSession()
            if putBack { try await session.restoreRecallMoveJoin(chainID: chainID) } else { try await session.retractRecallMoveJoin(chainID: chainID) }
            opened = [:]
            let token = UUID(); undoSteps[token] = (name, .moveJoin(tripID: tripID, chainID: chainID, putBack: !putBack))
            return EditResult(status: nil, undoToken: token)
        case .landmarkClear(let tripID, let visit, let redo):
            _ = try await openSession().clearLandmarkAnswer(tripID: tripID, restoring: visit, undoing: redo)
            opened = [:]
            let token = UUID(); undoSteps[token] = (name, .landmarkAnswer(tripID: tripID, visit: visit, decision: redo))
            return EditResult(status: nil, undoToken: token)
        case .landmarkAnswer(let tripID, let visit, let decision):
            return try await giveLandmarkAnswer(tripID: tripID, seen: visit, decision: decision, name: name)
        case .dayPlacement(let tripID, let changes):
            return try await writeDayPlacements(changes, tripID: tripID, name: name, note: nil)
        case .tray(let tripID, let photoIDs, let held):
            return try await setTray(TraySetParams(tripID: tripID, photoIDs: photoIDs, held: held))
        case .together(let tokens, let withdraws):
            for id in withdraws { followUps[id] = nil }
            var redo: [UUID] = []
            for token in tokens.reversed() where undoSteps[token] != nil {
                if let next = try await undoEdit(token).undoToken { redo.append(next) }
            }
            let token = UUID(); undoSteps[token] = (name, .together(redo, withdraws: []))
            return EditResult(status: nil, undoToken: token)
        case .notebook(let tripID, let dayID, let cells):
            let done = try await editJournal(tripID: tripID, dayID: dayID, expected: nil, cellID: nil, name: name) { notebook, _ in
                notebook = try JournalNotebook(cells: cells)
            }
            return EditResult(status: nil, undoToken: done.undoToken)
        case .retractRoute(let routeID):
            _ = try await openSession().retractRecallOwnerRoute(routeID: routeID)
            return routeChanged(String(localized: "자동 경로로 되돌렸습니다"), name: name, undo: .restoreRoute(routeID))
        case .restoreRoute(let routeID):
            _ = try await openSession().restoreRecallOwnerRoute(routeID: routeID)
            return routeChanged(String(localized: "직접 그린 경로를 다시 그렸습니다"), name: name, undo: .retractRoute(routeID))
        case .restoreRouteRevision(let routeID, let revisionID):
            let session = try openSession()
            let before = try await session.recallOwnerRouteHistory(tripID: try await routeTrip(routeID)).last { $0.routeID == routeID && !$0.isRetracted }
            _ = try await session.restoreRecallOwnerRoute(revisionID: revisionID)
            return routeChanged(String(localized: "직접 그린 경로를 다시 그렸습니다"), name: name,
                                undo: before.map { .restoreRouteRevision(routeID: routeID, revisionID: $0.id) } ?? .retractRoute(routeID))
        }
    }

    // MARK: 자동 경로로 되돌리기

    /// What 자동 경로로 되돌리기 takes back on one hop (`ArchiveStore.HopRevertParts`): the owner's route drawn over it,
    /// the pinned route standing for it, its saved stages and the mode saved on its move.
    struct HopParts: Sendable {
        var tripID: UUID, analysisID: UUID, movementID: UUID, start: Date, end: Date
        var ownerRouteID: UUID?, pinID: UUID?, partitionID: UUID?
        var looksForPins = false, looksForStages = false
        var mode: (mode: TravelMode, name: String?)?
    }

    /// 자동 경로로 되돌리기 on a hop (`ArchiveStore.revertHop`, `takeBackHop`): every part the owner set there is taken
    /// back at once, each appended so its history stays; ⌘Z puts all of it back (`putBackHop`). Offered only when the
    /// owner drew, pinned or staged something there (`hopRevert`): a mode alone is what 모름으로 두기 takes back.
    private func revertHop(_ input: HopRevertParams) async throws -> EditResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard !trip.workspace.isHistorical, let analysisID = trip.workspace.analysis?.id else {
            throw ServiceError(kind: "unsupported", message: String(localized: "이 여행에서는 경로를 그릴 수 없습니다"))
        }
        let movement = trip.workspace.analysis?.movements.first { $0.id == input.movementID }
        guard let start = input.start ?? movement?.start, let end = input.end ?? movement?.end else { throw ServiceError.notFound("Move \(input.movementID)") }
        let (ownerRouteID, earlier, stages) = Self.ownerParts(trip, movementID: input.movementID, start: start, end: end)
        let request = input.requestID.flatMap { id in trip.requests.values.first { $0.id == id } }
        let reviews = (snapshot?.trips.reviews ?? []).filter { $0.analysisID == analysisID && $0.candidateID == input.movementID }
        let history = HopModeHistory(reviews: reviews, candidateID: input.movementID, analysisID: analysisID)
        let saved = (request.map { $0.stageID == nil } ?? true) ? history.current : nil
        guard ownerRouteID != nil || earlier || stages else {
            throw ServiceError(kind: "unsupported", message: String(localized: "이 이동에는 직접 그리거나 고정한 경로가 없습니다"))
        }
        var parts = HopParts(tripID: input.tripID, analysisID: analysisID, movementID: input.movementID, start: start, end: end)
        parts.ownerRouteID = ownerRouteID
        // A pin over stages goes with them, and must come back with them: it is looked for with the stages too.
        parts.looksForPins = true
        parts.looksForStages = stages
        if let saved { parts.mode = (saved, history.currentName) }
        return try await applyHopParts(parts, putBack: false)
    }

    /// What the owner set on a hop (`ArchiveStore.hopRevert`): a drawn route covering it, an earlier drawn or
    /// pinned line over its time, saved stages. 자동 경로로 되돌리기 is offered only when one of them is there.
    static func ownerParts(_ trip: OpenTrip, movementID: UUID, start: Date, end: Date) -> (ownerRouteID: UUID?, earlier: Bool, stages: Bool) {
        let layers = trip.presentation.map.map.layers
        var spans: [UUID: DateInterval] = [:]
        for layer in layers { if let id = layer.ownerRouteID { spans[id] = DateInterval(start: layer.start, end: max(layer.start, layer.end)) } }
        let ownerRouteID = spans.first { RecallOwnerRouteCoverage.covers(start: start, end: end, spans: [$0.value]) }?.key
        let earlier = layers.contains { layer in
            layer.ownerRouteID == nil && layer.kind == .reviewedHypothesis
                && (layer.title == RecallOwnerRoute.title || layer.title.hasPrefix("사용자 핀")) && layer.start < end && layer.end > start
        }
        let stages = trip.presentation.partitions.contains { $0.revision.movementID == movementID }
        return (ownerRouteID, earlier, stages)
    }

    private func applyHopParts(_ parts: HopParts, putBack: Bool) async throws -> EditResult {
        let session = try openSession()
        var parts = parts
        if !putBack {
            if let mode = parts.mode {
                _ = try await session.reviewTripMove(tripID: parts.tripID, analysisID: parts.analysisID, movementID: parts.movementID,
                    decision: .unreviewed, title: "자동 선택", mode: .unknown, reason: "동선 수정 이력에서 자동 선택으로 되돌림")
                _ = mode
            }
            if let routeID = parts.ownerRouteID { _ = try await session.retractRecallOwnerRoute(routeID: routeID) }
            if parts.looksForPins {
                parts.pinID = try await session.activeRecallPinnedRouteID(tripID: parts.tripID, movementID: parts.movementID, start: parts.start, end: parts.end)
            }
            if parts.looksForStages {
                let partitions = try await session.recallRoutePartitions(tripID: parts.tripID)
                parts.partitionID = (partitions.first { $0.movementID == parts.movementID }
                    ?? partitions.first { $0.start <= parts.start && $0.end >= parts.end })?.id
            }
            parts.looksForPins = false; parts.looksForStages = false
            if let pinID = parts.pinID { parts.pinID = try await session.retractRecallPinnedRoute(id: pinID, reason: "일정에서 자동 경로로 되돌림").id }
            if let partitionID = parts.partitionID {
                parts.partitionID = try await session.retractRecallRoutePartition(id: partitionID, reason: "일정에서 자동 경로로 되돌림").id
            }
        } else {
            if let mode = parts.mode {
                let title = mode.name ?? RecallUnknownHopText.choiceTitle(mode.mode)
                _ = try await session.reviewTripMove(tripID: parts.tripID, analysisID: parts.analysisID, movementID: parts.movementID,
                    decision: .accepted, title: title, mode: mode.mode,
                    reason: mode.name != nil ? RecallOtherMode.reason : "일정의 구간에서 직접 고른 이동 수단")
            }
            if let partitionID = parts.partitionID {
                parts.partitionID = try await session.restoreRecallRoutePartition(id: partitionID, reason: "자동 경로로 되돌리기를 취소함").id
            }
            if let pinID = parts.pinID { parts.pinID = try await session.restoreRecallPinnedRoute(id: pinID, reason: "자동 경로로 되돌리기를 취소함").id }
            if let routeID = parts.ownerRouteID { _ = try await session.restoreRecallOwnerRoute(routeID: routeID) }
        }
        snapshot = try? await session.snapshot()
        return routeChanged(putBack ? String(localized: "되돌리기 전의 경로를 다시 그렸습니다") : String(localized: "자동 경로로 되돌렸습니다"),
                            name: String(localized: "자동 경로로 되돌리기"), undo: .hopParts(parts, putBack: !putBack))
    }

    // MARK: 여행에서 빼기 / 되돌리기

    /// Takes photos out of a trip or puts them back (`ArchiveStore.changeTripMembership`, `saveMembership`): the trip is
    /// saved, its day records follow, the new revision is analysed with every unchanged road carried along (an undo
    /// gives the moves it brings back the roads they had, `roadsFrom`), and the days the photos are on are worked out
    /// again. The photos stay in the library. ⌘Z (`undoToken`) puts them back.
    private func changeMembership(tripID: UUID, removing: Set<UUID>, adding: Set<UUID>, journals: [JournalPhotoRemoval],
                                  roadsFrom: UUID?) async throws -> EditResult {
        let session = try openSession()
        guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
        let open = try await loadTrip(tripID, reloading: true)
        let workspace = open.workspace, trip = workspace.revision.trip
        guard !workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        let before = Set(trip.photoIDs)
        let removed = removing.intersection(before), added = adding.subtracting(before)
        guard !removed.isEmpty || !added.isEmpty else { return EditResult(status: nil, undoToken: nil) }
        let after = before.subtracting(removed).union(added)
        // The days the photos are on: their route is worked out again without (or with) them.
        let times = workspace.photos.filter { removed.union(added).contains($0.id) }.compactMap(\.time)
        var days = open.days.filter { day in times.contains(where: day.contains) }
        _ = try await session.saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
            photoIDs: Array(after), evidenceSourceIDs: trip.evidenceSourceIDs)
        // Records are given back first, as a record rewritten by a removal is no longer the one to give back.
        _ = try await session.restoreTripJournals(journals)
        let removals = try await session.removePhotosFromTripJournals(tripID: trip.id, photoIDs: removed)
        if let state = try? await session.journalSnapshot() { opened[tripID]?.journalDays = state.writtenDays(tripID: tripID) }
        if let previous = workspace.analysis,
           let next = try? await session.analyzeTrip(tripID: trip.id, photoEvidence: .exifGPSAndCorrections,
                carryingUnchangedRoads: true, restoringRoadsFrom: roadsFrom) {
            if !workspace.isAnalysisStale, previous.id != next.id, let pass = tripWidePasses[trip.id] {
                tripWidePasses[trip.id] = pass.following(from: previous.id, to: next.id, days: days, addsPositions: !added.isEmpty)
            }
        }
        // A photo put back may stand where no airport was looked for: the next pass collects them again.
        if !added.isEmpty { tripWidePasses[trip.id]?.airportsHold = false }
        snapshot = try? await session.snapshot(); opened = [:]; editorCatalog = nil
        // Photos put back: their own times decide their days, now that they are in the trip again.
        if !added.isEmpty, let reopened = try? await loadTrip(tripID, reloading: true) {
            let back = reopened.workspace.photos.filter { added.contains($0.id) }.compactMap(\.time)
            days = TripWidePass.union(days, reopened.days.filter { day in back.contains(where: day.contains) })
        }
        let status = removed.isEmpty
            ? String(localized: "\(String(describing: AppLanguage.photos(added.count, prefixed: true)))을 여행에 되돌렸습니다.")
            : String(localized: "\(String(describing: AppLanguage.photos(removed.count, prefixed: true)))을 여행에서 뺐습니다. 사진은 보관함에 남아 있습니다 · ⌘Z로 되돌리기")
        let token = UUID()
        undoSteps[token] = (removed.isEmpty ? String(localized: "사진 되돌리기") : String(localized: "여행에서 사진 빼기"),
            .membership(tripID: tripID, removing: added, adding: removed, journals: removals, roadsFrom: workspace.analysis?.id))
        await queueRoutePass(tripID: tripID, days: days, addsPositions: !added.isEmpty)
        return EditResult(status: status, undoToken: token)
    }


    // MARK: 틈의 사진 넣기 (ArchiveStore+GapInsert)

    /// The span of a gap of `day`: from the photo before it to the photo after it (the day's edge where there is none).
    private func gapTimes(_ input: GapPhotosParams, in open: OpenTrip) throws -> (day: TripRecallDay, before: Date?, after: Date?, window: DateInterval) {
        let day = try self.day(input.day, of: open)
        let times = Dictionary(open.workspace.photos.compactMap { moment in moment.time.map { (moment.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let before = input.beforePhotoID.flatMap { times[$0] }, after = input.afterPhotoID.flatMap { times[$0] }
        let start = before ?? day.interval.start
        return (day, before, after, DateInterval(start: start, end: max(start, after ?? day.interval.end)))
    }

    /// What the 사진 strip offers for a gap (`ArchiveStore.gapPhotoCandidates`): photos the owner took out of the trip near the
    /// gap's time first, then library photos taken between the items either side.
    private func gapPhotos(_ input: GapPhotosParams) async throws -> GapPhotosResult {
        let open = try await loadTrip(input.tripID, reloading: false)
        guard !open.workspace.isHistorical else { return GapPhotosResult(photos: []) }
        let gap = try gapTimes(input, in: open)
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        let trip = open.workspace.revision.trip, members = Set(trip.photoIDs)
        let catalog = TripPhotoPeriodCatalog.make(photos: snapshot.photos, temporal: snapshot.temporal, trips: try await openSession().tripRevisionHistory(),
                                                  tripID: trip.id, members: members, zones: [])
        let found = TripGapPhotos.candidates(times: catalog.times, members: members, takenOut: catalog.takenOut,
                                             elsewhere: catalog.elsewhere, window: gap.window)
        let records = snapshot.photosByID
        let library = session?.url
        let stored = await storedThumbnail()
        return GapPhotosResult(photos: found.map { candidate in
            let thumb = library?.appendingPathComponent("Thumbnails/\(candidate.id.uuidString).jpg", isDirectory: false)
            return GapPhoto(photoID: candidate.id, filename: records[candidate.id]?.filename.composed,
                time: candidate.time, localTime: Self.clock(candidate.time, zone: gap.day.timeZoneID(at: candidate.time, fallback: trip.timeZoneID)),
                thumbPath: thumb.flatMap { stored($0) ? Self.nativePath($0.path) : nil },
                removedFromTrip: candidate.origin == .takenOut,
                standsInGap: TripGapPhotos.standsInGap(candidate.time, after: gap.window.start, before: gap.window.end))
        })
    }

    /// The times `count` photos let go in a gap take (`ArchiveStore.landingTimes`): evenly between the photos either side, kept
    /// inside the day, each at least a second after the one before it; empty when they do not fit.
    func gapLandingTimes(_ count: Int, before: Date?, after: Date?, day: TripRecallDay) -> [Date] {
        func keepOrder(_ times: [Date]) -> [Date] {
            let bounds = [before].compactMap { $0 } + times + [after].compactMap { $0 }
            return zip(bounds, bounds.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= EditSlot.leastStep } ? times : []
        }
        guard count > 0 else { return [] }
        if let before, let after, after.timeIntervalSince(before) < Double(count + 1) * EditSlot.leastStep { return [] }
        var times = EditSlot.slotTimes(before: before, after: after, count: count)
        if times.isEmpty { return EditSlot.slotTimes(before: day.interval.start, after: day.interval.end, count: count) }
        if before == nil, let first = times.first, first < day.interval.start {
            times = EditSlot.slotTimes(before: day.interval.start, after: after, count: count)
        }
        if after == nil, let last = times.last, last >= day.interval.end {
            times = EditSlot.slotTimes(before: before, after: day.interval.end.addingTimeInterval(-1), count: count)
        }
        return keepOrder(times)
    }

    /// 사진 넣기 / 여행에 되돌리기 (`ArchiveStore.insertGapPhoto`): the photos join the trip; with a gap, one whose own time lies
    /// outside it takes the gap's time as an estimate, and 위치도 인접 사진과 맞게 수정할까요? follows. One undo step.
    private func addTripPhotos(_ input: TripAddPhotosParams) async throws -> EditResult {
        let ids = Array(NSOrderedSet(array: input.photoIDs)) as? [UUID] ?? input.photoIDs
        guard let dayID = input.day, !ids.isEmpty else {
            return try await changeMembership(tripID: input.tripID, removing: [], adding: Set(input.photoIDs), journals: [], roadsFrom: nil)
        }
        let open = try await loadTrip(input.tripID, reloading: false)
        guard !open.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        let gap = try gapTimes(GapPhotosParams(tripID: input.tripID, day: dayID, beforePhotoID: input.beforePhotoID, afterPhotoID: input.afterPhotoID), in: open)
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        let trip = open.workspace.revision.trip, members = Set(trip.photoIDs)
        let catalog = TripPhotoPeriodCatalog.make(photos: snapshot.photos, temporal: snapshot.temporal, trips: try await openSession().tripRevisionHistory(),
                                                  tripID: trip.id, members: members, zones: [])
        let outside = ids.filter { id in !members.contains(id) && !TripGapPhotos.standsInGap(catalog.times[id], after: gap.window.start, before: gap.window.end) }
        var estimates: [UUID: ClockParameters?] = [:]
        if !outside.isEmpty {
            let times = gapLandingTimes(outside.count, before: gap.before, after: gap.after, day: gap.day)
            guard times.count == outside.count else {
                throw ServiceError(kind: "failed", message: String(localized: "사진이 너무 가까운 시각이라 그 사이에는 넣을 수 없습니다"))
            }
            for (id, time) in zip(outside, times) {
                estimates[id] = ClockParameters(timeZoneID: gap.day.timeZoneID(at: time, fallback: trip.timeZoneID), estimatedCaptureTime: time)
            }
        }
        let placeKinds = TimeChangeFollowUps.placeKinds(outside, workspace: open.workspace)
        let joined = try await changeMembership(tripID: input.tripID, removing: [], adding: Set(ids), journals: [], roadsFrom: nil)
        guard !estimates.isEmpty else { return joined }
        var written = try await writeClocks(estimates, name: String(localized: "사진 넣기"), replaying: false)
        let start = TimeChangeStart(trip: open, oldDay: nil, places: placeKinds, cameraTime: [])
        try await followTimeChange(of: outside, by: 0, start: start, plainShift: false,
                                   placeQuestion: String(localized: "위치도 인접 사진과 맞게 수정할까요?"), into: &written)
        let tokens = [joined.undoToken, written.undoToken].compactMap { $0 }
        var token = written.undoToken
        if tokens.count == 2 {
            token = UUID(); undoSteps[token!] = (String(localized: "사진 넣기"), .together(tokens, withdraws: []))
        }
        var result = EditResult(status: joined.status ?? written.status, undoToken: token)
        result.followUps = written.followUps; result.notice = written.notice
        return result
    }

    // MARK: 임시 보관함

    /// 임시 보관함에 넣기 / 그대로 되돌리기 (`ArchiveStore.setTrayHeld`): photos of the trip are held off the maps and out of the
    /// route, or let back in; one undo step. Only photos whose state changes count; the days they are on are worked out again
    /// once the edits settle.
    func setTray(_ input: TraySetParams) async throws -> EditResult {
        let session = try openSession()
        let open = try await loadTrip(input.tripID, reloading: false)
        guard !open.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        let members = Set(open.workspace.revision.trip.photoIDs)
        let current = Set(try await session.trayPhotoIDs(tripID: input.tripID))
        var seen = Set<UUID>()
        let changed = input.photoIDs.filter { members.contains($0) && current.contains($0) != input.held && seen.insert($0).inserted }
        guard !changed.isEmpty else { return EditResult(status: nil, undoToken: nil) }
        _ = try await session.setTrayHold(tripID: input.tripID, photoIDs: changed, held: input.held)
        opened = [:]
        await scheduleEditRecalculation(retimed: [], replaced: Set(changed), previousTimes: [])
        let token = UUID()
        let name = input.held ? String(localized: "임시 보관함에 넣기") : String(localized: "그대로 되돌리기")
        undoSteps[token] = (name, .tray(tripID: input.tripID, photoIDs: changed, held: !input.held))
        return EditResult(status: name, undoToken: token)
    }

    // MARK: 받은 사진 추정

    /// 추정 시간 쓰기 / 추정 거두기 / 앱 추정으로 되돌리기 (`ArchiveStore.decideReceivedPhoto`): the owner's word on where and when
    /// a photo someone sent was placed; the day it touches is worked out again. One undo step.
    private func decideReceivedPhoto(_ input: EstimateDecisionParams) async throws -> EditResult {
        let session = try openSession()
        let before = try await tripPhotoTimes([input.photoID])
        let status: String
        switch input.decision {
        case "confirm":
            try await session.confirmSharedPhotoEstimate(tripID: input.tripID, photoID: input.photoID)
            status = String(localized: "받은 사진의 추정 시각과 위치를 확인했습니다. 원본 사진은 그대로입니다.")
        case "reject":
            try await session.rejectSharedPhotoEstimate(tripID: input.tripID, photoID: input.photoID)
            status = String(localized: "받은 사진의 추정을 거두었습니다. 원본 사진은 그대로입니다.")
        case "reopen":
            try await session.reopenSharedPhotoEstimate(tripID: input.tripID, photoID: input.photoID)
            status = String(localized: "받은 사진의 추정을 다시 앱이 정한 값으로 되돌렸습니다.")
        default: throw ServiceError(kind: "invalid", message: "decision must be confirm, reject or reopen")
        }
        snapshot = try? await session.snapshot(); opened = [:]
        await scheduleEditRecalculation(retimed: [input.photoID], replaced: [], previousTimes: before)
        let opposite = input.decision == "reopen" ? input.reopening : "reopen"
        let name = String(localized: "받은 사진 추정")
        guard let opposite else { return EditResult(status: status, undoToken: nil) }
        let token = UUID()
        undoSteps[token] = (name, .estimate(EstimateDecisionParams(tripID: input.tripID, photoID: input.photoID, decision: opposite,
            reopening: input.decision == "reopen" ? nil : input.decision)))
        return EditResult(status: status, undoToken: token)
    }

    // MARK: 사진 위치 선택

    /// 기록된 위치 쓰기 / 추정 위치 쓰기 / 앱 추정으로 되돌리기 (`ArchiveStore.choosePhotoPlacement`). Confirming the place of a received
    /// photo confirms its estimate (`decideReceivedPhoto`). The day the photo is on is worked out again. One undo step.
    private func choosePlacement(_ input: PlacementChoiceParams) async throws -> EditResult {
        let session = try openSession()
        let choice: PhotoPlacementChoice.Choice?
        switch input.choice {
        case nil, "estimate": choice = nil
        case "recorded": choice = .recorded
        case "confirmed": choice = .confirmed
        default: throw ServiceError(kind: "invalid", message: "choice must be recorded, confirmed or estimate")
        }
        if choice == .confirmed, (try? await session.sharedPhotoPlacements(tripID: input.tripID))?[input.photoID] != nil {
            return try await decideReceivedPhoto(EstimateDecisionParams(tripID: input.tripID, photoID: input.photoID, decision: "confirm", reopening: "reopen"))
        }
        let previous = (try? await session.photoPlacementChoices(tripID: input.tripID))?[input.photoID]
        try await session.choosePhotoPlacement(tripID: input.tripID, photoID: input.photoID, choice: choice)
        snapshot = try? await session.snapshot(); opened = [:]
        await scheduleEditRecalculation(retimed: [], replaced: [input.photoID], previousTimes: [])
        let token = UUID()
        undoSteps[token] = (String(localized: "사진 위치 선택"), .placement(tripID: input.tripID, photoID: input.photoID, choice: previous))
        let status = switch choice {
        case .recorded: String(localized: "사진에 기록된 위치를 그대로 씁니다.")
        case .confirmed: String(localized: "추정한 위치로 확정했습니다. 원본 사진은 그대로입니다.")
        default: String(localized: "앱이 추정한 위치를 씁니다.")
        }
        return EditResult(status: status, undoToken: token)
    }

    // MARK: 숨긴 사진

    /// 사진 숨김 / 숨긴 사진 다시 보이기 (`ArchiveStore.setOffRoutePhotos`): nothing leaves the trip and the route is the same
    /// either way, so no day is recalculated.
    private func hidePhotos(tripID: UUID, ids: [UUID], hidden: Bool) async throws -> EditResult {
        let session = try openSession()
        guard !ids.isEmpty else { return EditResult(status: nil, undoToken: nil) }
        try await session.choosePhotoPlacements(tripID: tripID, photoIDs: ids, choice: hidden ? .hidden : nil)
        opened = [:]
        let name = hidden ? String(localized: "사진 숨김") : String(localized: "숨긴 사진 다시 보이기")
        let token = UUID(); undoSteps[token] = (name, .hidden(tripID: tripID, photoIDs: ids, hidden: !hidden))
        let count = String(describing: AppLanguage.photos(ids.count, prefixed: true))
        return EditResult(status: hidden ? String(localized: "\(count)을 일정과 지도에서 숨겼습니다. 여행과 원본에는 그대로 있습니다.")
                                         : String(localized: "숨긴 \(count)을 일정에 다시 보입니다."), undoToken: token)
    }

    // MARK: 이동 합치기·나누기

    /// 다음 이동과 합치기 / 이동 나누기 / 이 사진들을 이동에 넣기 (`ArchiveStore.joinMoves`, `splitMoves`): the owner's word on which
    /// moves are one line, kept with the trip; one undo step.
    private func saveMoveJoin(_ input: MoveJoinParams) async throws -> EditResult {
        let session = try openSession()
        let name = input.apart ? String(localized: "이동 나누기") : String(localized: "이동 합치기")
        let saved = try await session.saveRecallMoveJoin(tripID: input.tripID, kind: input.apart ? .apart : .join, start: input.start,
                                                         end: max(input.start, input.end), takesPhotos: input.takesPhotos ?? false)
        opened = [:]
        let token = UUID(); undoSteps[token] = (name, .moveJoin(tripID: input.tripID, chainID: saved.chainID, putBack: false))
        return EditResult(status: name, undoToken: token)
    }

    // MARK: 위치 (places without a photo, put in the itinerary by hand)

    static func placeStopSymbol(_ kind: TripPlaceStop.Kind) -> String {
        switch kind {
        case .airportTerminal: "airplane"
        case .landmark: "building.columns"
        case .place: "mappin"
        }
    }

    /// 위치 추가 / 이름 바꾸기 / 옮기기 / 시각 바꾸기 (`ArchiveStore.addPlaceStop`, `updatePlaceStop`): a new stop needs a name,
    /// a place and a time; a changed one (`id` of a stop in the trip) takes the fields given. One undo step.
    private func savePlaceStop(_ input: PlaceStopSaveParams) async throws -> EditResult {
        let session = try openSession()
        let open = try await loadTrip(input.tripID, reloading: false)
        guard !open.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        let kind = try input.kind.map { raw -> TripPlaceStop.Kind in
            guard let kind = TripPlaceStop.Kind(rawValue: raw) else { throw ServiceError(kind: "invalid", message: "kind must be place, airportTerminal or landmark") }
            return kind
        }
        let coordinate: GeoCoordinate? = try {
            guard let latitude = input.latitude, let longitude = input.longitude else { return nil }
            return try GeoCoordinate(latitude: latitude, longitude: longitude)
        }()
        let existing = TripPlaceStop.latest(try await session.tripPlaceStopRevisions(tripID: input.tripID))
        let revision: TripPlaceStop
        let name: String
        if let id = input.id, let stop = existing.first(where: { $0.id == id }), stop.isActive {
            revision = stop.revised(name: input.name, coordinate: coordinate, time: input.time,
                                    timeIsEstimate: input.time == nil ? input.timeIsEstimate : (input.timeIsEstimate ?? false), kind: kind)
            name = input.name != nil ? String(localized: "위치 이름 바꾸기") : coordinate != nil ? String(localized: "위치 옮기기") : String(localized: "위치 바꾸기")
        } else {
            guard let title = input.name, let coordinate, let time = input.time else {
                throw ServiceError(kind: "invalid", message: "A new place stop needs name, latitude, longitude and time")
            }
            revision = TripPlaceStop(id: input.id ?? UUID(), tripID: input.tripID, name: title, coordinate: coordinate, time: time,
                                     timeIsEstimate: input.timeIsEstimate ?? false, kind: kind ?? .place, source: .mapPoint, suggestionKey: nil)
            name = String(localized: "위치 추가")
        }
        return try await commitPlaceStops(tripID: input.tripID, revisions: [revision],
                                          before: Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) }), name: name)
    }

    /// 이름 바꾸기 on a place block (`RecallDayTimelineView.renameBlock`): the 위치 that names the block takes the name; a block named
    /// only by its photos gets a 위치 at its start, where its first photo is shown.
    private func renameBlock(_ input: BlockRenameParams) async throws -> EditResult {
        let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ServiceError.invalidParams("The name is empty") }
        if let namer = input.namerID {
            return try await savePlaceStop(PlaceStopSaveParams(tripID: input.tripID, id: namer, name: name, latitude: nil, longitude: nil,
                                                               time: nil, timeIsEstimate: nil, kind: nil))
        }
        guard let photoID = input.photoID, let start = input.start else { throw ServiceError.invalidParams("A block without a 위치 needs photoID and start") }
        let open = try await loadTrip(input.tripID, reloading: false)
        guard let moment = open.workspace.photos.first(where: { $0.id == photoID }) else { throw ServiceError.notFound("Photo \(photoID)") }
        let estimates = open.placements.estimates
        let place = TimeChangeFollowUps.shownCoordinate(of: moment, estimates: estimates)
            ?? (open.placements.impossible.contains(photoID) ? nil : estimates[photoID])
        guard let place else { throw ServiceError(kind: "invalid", message: String(localized: "이 블록의 사진이 놓인 위치를 찾지 못했습니다.")) }
        return try await savePlaceStop(PlaceStopSaveParams(tripID: input.tripID, id: nil, name: name, latitude: place.latitude, longitude: place.longitude,
                                                           time: start, timeIsEstimate: false, kind: nil))
    }

    /// 일정에서 빼기 (`ArchiveStore.removePlaceStop`).
    private func removePlaceStop(_ input: PlaceStopRemoveParams) async throws -> EditResult {
        let existing = TripPlaceStop.latest(try await openSession().tripPlaceStopRevisions(tripID: input.tripID))
        guard let stop = existing.first(where: { $0.id == input.id }), stop.isActive else { throw ServiceError.notFound("Place stop \(input.id)") }
        return try await commitPlaceStops(tripID: input.tripID, revisions: [stop.revised(state: .removed)],
                                          before: Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) }), name: String(localized: "위치 빼기"))
    }

    /// Keeps the revisions, gives the undo (each stop's revision from before, a new stop removed), and works the days they touch
    /// out again (`ArchiveStore.commitPlaceStops`, `schedulePlaceStopRecalculation`).
    func commitPlaceStops(tripID: UUID, revisions: [TripPlaceStop], before: [UUID: TripPlaceStop], name: String) async throws -> EditResult {
        let session = try openSession()
        let open = try await loadTrip(tripID, reloading: false)
        guard !open.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        _ = try await session.savePlaceStops(revisions)
        let inverse = revisions.map { revision in before[revision.id].map { $0.revised() } ?? revision.revised(state: .removed) }
        opened = [:]
        let reopened = try await loadTrip(tripID, reloading: true)
        let times = revisions.map(\.time) + revisions.compactMap { before[$0.id]?.time }
        let touched = reopened.days.filter { day in times.contains { day.contains($0) } }
        if !touched.isEmpty { await queueRoutePass(tripID: tripID, days: touched) }
        let token = UUID(); undoSteps[token] = (name, .placeStops(tripID: tripID, revisions: inverse))
        return EditResult(status: name, undoToken: token)
    }

    // MARK: 명소 방문 ("여기 방문했구나?")

    /// The trip's landmark visits as the itinerary and map ask about them (`ArchiveStore.recallLandmarkVisits`).
    private func landmarkVisits(_ tripID: UUID) async throws -> LandmarkVisitsResult {
        let trip = try await loadTrip(tripID, reloading: false)
        let visits = (trip.landmarks?.visits ?? []).map { visit in
            LandmarkVisitInfo(id: visit.id, title: visit.title, shownTitle: visit.shownTitle, photoIDs: visit.memberPhotoIDs,
                start: visit.start, end: visit.end, latitude: visit.latitude, longitude: visit.longitude,
                confirmed: visit.isConfirmed, quiet: visit.isDemoted, seenInPhotos: visit.isSeenInPhotos,
                alternatives: visit.alternatives.map { LandmarkAlternativeInfo(key: $0.key, name: $0.name, shownName: $0.shownName) })
        }
        return LandmarkVisitsResult(tripID: tripID, visits: visits)
    }

    /// 맞아요 (명소 추가), 여기가 아니에요 (추천 지우기), 대신 <name>: kept with the trip, one undo step
    /// (`ArchiveStore.answerLandmarkVisit`).
    private func answerLandmark(_ input: LandmarkAnswerParams) async throws -> EditResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard let visit = trip.landmarks?.visit(input.visitID) else {
            throw ServiceError(kind: "gone", message: String(localized: "그사이 명소를 다시 찾으면서 이 추천이 없어져 답을 저장하지 않았습니다."))
        }
        let decision: LandmarkVisitAnswer.Decision
        switch input.decision {
        case "confirmed": decision = .confirmed
        case "rejected": decision = .rejected
        case "chose":
            guard let key = input.alternativeKey, let other = visit.alternatives.first(where: { $0.key == key }) else {
                throw ServiceError(kind: "invalid", message: "alternativeKey is not one of the visit's alternatives")
            }
            decision = .chose(key: other.key, name: other.name, latitude: other.latitude, longitude: other.longitude)
        default: throw ServiceError(kind: "invalid", message: "decision must be confirmed, rejected or chose")
        }
        let name: String
        switch decision {
        case .confirmed: name = String(localized: "명소 추가")
        case .rejected: name = String(localized: "추천 지우기")
        default: name = String(localized: "다른 명소로 바꾸기")
        }
        return try await giveLandmarkAnswer(tripID: input.tripID, seen: visit, decision: decision, name: name)
    }

    func giveLandmarkAnswer(tripID: UUID, seen: RecallLandmarkVisit, decision: LandmarkVisitAnswer.Decision, name: String) async throws -> EditResult {
        guard try await openSession().answerLandmarkVisit(tripID: tripID, seen: seen, decision: decision) != nil else {
            throw ServiceError(kind: "gone", message: String(localized: "그사이 명소를 다시 찾으면서 이 추천이 없어져 답을 저장하지 않았습니다."))
        }
        opened = [:]
        let token = UUID(); undoSteps[token] = (name, .landmarkClear(tripID: tripID, visit: seen, redo: decision))
        return EditResult(status: name, undoToken: token)
    }

    // MARK: 경로 그리기 (a route drawn by hand between two photos of one day)

    /// Opens a drawing (`ArchiveStore.startRouteDrawing`): between two photos, or over a move (its two end photos,
    /// `hopEndPhotos`), or a saved route opened again to be changed (`routeID`). Both ends are always known.
    private func routeDraft(_ input: RouteDraftParams) async throws -> RouteDraft {
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard !trip.workspace.isHistorical, trip.workspace.analysis != nil else {
            throw ServiceError(kind: "unsupported", message: String(localized: "이 여행에서는 경로를 그릴 수 없습니다"))
        }
        let session = try openSession()
        var editing: RecallOwnerRoute?
        if let routeID = input.routeID {
            editing = try await session.recallOwnerRouteHistory(tripID: input.tripID).last { $0.routeID == routeID && !$0.isRetracted }
            guard editing != nil else { throw ServiceError.notFound("Route \(routeID)") }
        }
        // A photo a route can start or end at: it has a time, the map shows it, and it lies on a trip day.
        func endpoint(_ photoID: UUID) -> (photo: TripPhotoMoment, time: Date, coordinate: GeoCoordinate, day: TripRecallDay)? {
            guard let photo = trip.workspace.photos.first(where: { $0.photoID == photoID }), let time = photo.time,
                  let coordinate = trip.shownCoordinate(of: photo) ?? trip.placements.estimates[photo.id], !coordinate.isNullIsland,
                  let index = TripRecallDay.index(containing: time, in: trip.days) else { return nil }
            return (photo, time, coordinate, trip.days[index])
        }
        var startID = input.startPhotoID ?? editing?.startPhotoID, endID = input.endPhotoID ?? editing?.endPhotoID
        if let movementID = input.movementID {
            guard let movement = trip.workspace.analysis?.movements.first(where: { $0.id == movementID }) else {
                throw ServiceError(kind: "changed", message: String(localized: "이 이동은 경로를 다시 찾으며 바뀌었습니다 · 일정에서 다시 고르세요"))
            }
            let hopDay = TripRecallDay.index(containing: movement.start, in: trip.days).map { trip.days[$0].id }
            let timed = trip.workspace.photos.compactMap { photo in photo.time.map { (id: photo.photoID, time: $0) } }.sorted { $0.time < $1.time }
            let ends = OwnerRouteEnds.hopEnds(timed, start: movement.start, end: movement.end) { id in endpoint(id)?.day.id == hopDay }
            guard ends.start != nil else { throw ServiceError(kind: "unsupported", message: String(localized: "이 구간 앞뒤에 위치가 있는 사진이 없어 경로를 그릴 수 없습니다")) }
            guard ends.end != nil else { throw ServiceError(kind: "unsupported", message: String(localized: "이 구간 뒤에 위치가 있는 사진이 없어 경로를 그릴 수 없습니다")) }
            startID = ends.start; endID = ends.end
        }
        guard let startID, let endID, let first = endpoint(startID), let other = endpoint(endID), first.day.id == other.day.id,
              first.time != other.time, startID != endID else {
            throw ServiceError(kind: "unsupported", message: String(localized: "출발·도착 사진이 지도에 없어 경로를 그릴 수 없습니다"))
        }
        var (a, b) = (first, other)
        if b.time < a.time { swap(&a, &b) }
        let zone = a.day.timeZoneID(at: a.time, fallback: trip.workspace.revision.trip.timeZoneID)
        func end(_ point: (photo: TripPhotoMoment, time: Date, coordinate: GeoCoordinate, day: TripRecallDay)) -> RouteDraft.End {
            RouteDraft.End(photoID: point.photo.photoID, time: point.time, coordinates: [point.coordinate.latitude, point.coordinate.longitude])
        }
        let saved = editing.flatMap { $0.startPhotoID == a.photo.photoID && $0.endPhotoID == b.photo.photoID && $0.legs.count == $0.waypoints.count - 1 ? $0 : nil }
        return RouteDraft(dayKey: a.day.id, zoneID: zone, start: end(a), end: end(b),
            waypoints: saved?.waypoints.map { [$0.latitude, $0.longitude] }, legs: saved?.legs, editingRouteID: editing?.routeID)
    }

    /// One leg of the drawing, from one clicked point to the next, along the stored road areas (`OwnerRouteLegRouter`).
    /// A road leg no stored area holds comes back straight; the areas around it are then taken from the offline map or
    /// the hosted road pack (never the public server, `pullRouteDrawingAreas`) and the leg is asked once more.
    private func routeLeg(_ input: RouteLegParams) async throws -> RouteLegResult {
        let session = try openSession()
        guard let mode = TravelMode(rawValue: input.mode), input.from.count == 2, input.to.count == 2 else { throw ServiceError.invalidParams("from, to, mode") }
        let from = try GeoCoordinate(latitude: input.from[0], longitude: input.from[1])
        let to = try GeoCoordinate(latitude: input.to[0], longitude: input.to[1])
        var router = try await currentLegRouter(session)
        var leg = try await router.leg(from: from, to: to, mode: mode)
        if leg.basis != .roads, [.walking, .road, .cycling].contains(mode),
           case let source = await OpenStreetMapAreaSource.currentWithin().holdingPublicServerWhileBlocked().withoutPublicServer(),
           source.answersWithoutPublicServer,
           let fetched = try? await session.fetchOpenStreetMapAreas(alongDrawnLegs: [(from, to, mode)], source: source), fetched.added > 0 {
            legRouter = nil
            router = try await currentLegRouter(session)
            leg = try await router.leg(from: from, to: to, mode: mode)
        }
        return RouteLegResult(leg: leg, coordinates: leg.geometry.map { [$0.latitude, $0.longitude] })
    }

    private func currentLegRouter(_ session: LibrarySession) async throws -> OwnerRouteLegRouter {
        let areas = try await session.ownerRouteAreas()
        if let legRouter, legRouter.areas == areas { return legRouter }
        let router = OwnerRouteLegRouter(areas: areas) { [session] id in try await session.rawNetwork(datasetID: id) }
        legRouter = router
        return router
    }

    /// 저장 (`ArchiveStore.saveRouteDrawing`): the route as drawn, one appended revision; ⌘Z hands a new route back to the
    /// automatic lines, and draws an edited one as it was.
    private func saveRoute(_ input: RouteSaveParams) async throws -> EditResult {
        let session = try openSession()
        let trip = try await loadTrip(input.tripID, reloading: false)
        let day = input.dayKey.flatMap { key in trip.days.first { $0.id == key }?.interval }
        var previous: RecallOwnerRoute?
        if let id = input.routeID {
            previous = try await session.recallOwnerRouteHistory(tripID: input.tripID).last { $0.routeID == id && !$0.isRetracted }
        }
        let waypoints = try input.waypoints.map { try GeoCoordinate(latitude: $0[0], longitude: $0[1]) }
        let saved = try await session.saveRecallOwnerRoute(tripID: input.tripID, startPhotoID: input.startPhotoID, endPhotoID: input.endPhotoID,
            waypoints: waypoints, legs: input.legs, editing: input.routeID, day: day)
        let undo: EditStep = previous.map { .restoreRouteRevision(routeID: saved.routeID, revisionID: $0.id) } ?? .retractRoute(saved.routeID)
        return routeChanged(String(localized: "직접 그린 경로를 저장했습니다"), name: String(localized: "경로 저장"), undo: undo)
    }

    /// 경로 지우기 (`ArchiveStore.eraseOwnerRoute`): the route's time goes back to the automatic lines; ⌘Z draws it again.
    private func eraseRoute(_ routeID: UUID) async throws -> EditResult {
        _ = try await openSession().retractRecallOwnerRoute(routeID: routeID)
        return routeChanged(String(localized: "자동 경로로 되돌렸습니다"), name: String(localized: "경로 지우기"), undo: .restoreRoute(routeID))
    }

    private func routeTrip(_ routeID: UUID) async throws -> UUID {
        let session = try openSession()
        for trip in snapshot?.trips.trips ?? [] where try await session.recallOwnerRouteHistory(tripID: trip.trip.id).contains(where: { $0.routeID == routeID }) {
            return trip.trip.id
        }
        throw ServiceError.notFound("Route \(routeID)")
    }

    /// The trips read again after a route change; the status line and the ⌘Z step.
    private func routeChanged(_ status: String, name: String, undo: EditStep) -> EditResult {
        opened = [:]
        let token = UUID(); undoSteps[token] = (name, undo)
        return EditResult(status: status, undoToken: token)
    }

    func writeClocks(_ settings: [UUID: ClockParameters?], name: String, replaying: Bool) async throws -> EditResult {
        let session = try openSession()
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        let previous = Dictionary(uniqueKeysWithValues: settings.keys.map { ($0, snapshot.temporal.clockParameters(for: $0)) })
        var phases = PhaseTrace("writeClocks")
        let ids = Set(settings.keys), before = try await tripPhotoTimes(ids)
        phases.step("tripPhotoTimes")
        _ = try await session.correctClocks(settings, reason: Self.editReason(name))
        phases.step("correctClocks")
        // A time put back by ⌘Z or ⇧⌘Z is a new clock record: a reviewed estimate made for that time holds again.
        if replaying { _ = try await session.reviveReviewedEstimates(ids, reason: Self.editReason(name)) }
        self.snapshot = try? await session.snapshot(); opened = [:]
        phases.step("snapshot")
        await scheduleEditRecalculation(retimed: ids, replaced: [], previousTimes: before)
        let token = UUID(); undoSteps[token] = (name, .clocks(previous))
        return EditResult(status: nil, undoToken: token)
    }

    func writePlaces(_ settings: [UUID: PhotoPlaceSetting], name: String) async throws -> EditResult {
        let session = try openSession()
        let previous = try await session.setPhotoPlaces(settings, reason: Self.editReason(name))
        snapshot = try? await session.snapshot(); opened = [:]
        await scheduleEditRecalculation(retimed: [], replaced: Set(settings.keys), previousTimes: [])
        let token = UUID(); undoSteps[token] = (name, .places(previous))
        return EditResult(status: nil, undoToken: token)
    }

    /// The reason kept with an in-place edit's record, as 이전 고친 기록 lists it.
    private static func editReason(_ name: String) -> String { String(localized: "\(String(describing: name)) · 일정·지도에서 바로 고침") }

    /// The times the photos have in their trips now, before an edit moves them.
    private func tripPhotoTimes(_ ids: Set<UUID>) async throws -> [Date] {
        guard let snapshot else { return [] }
        var times: [Date] = []
        for trip in snapshot.trips.trips where !ids.isDisjoint(with: trip.trip.photoIDs) {
            if let open = try? await loadTrip(trip.trip.id, reloading: false) {
                times += open.workspace.photos.filter { ids.contains($0.id) }.compactMap(\.time)
            }
        }
        return times
    }

    /// One recalculation of the touched days or photos, 0.8 s after the last edit (`ArchiveStore.scheduleEditRecalculation`):
    /// a retime works out its days again (`recalculateDays`), a new place only the moves of those photos (`recalculateRoutes`).
    func scheduleEditRecalculation(retimed: Set<UUID>, replaced: Set<UUID>, previousTimes: [Date]) async {
        var pending = editRecalculation.map { ($0.retimed, $0.replaced, $0.previousTimes) } ?? ([], [], [])
        editRecalculation?.task.cancel()
        pending.0.formUnion(retimed); pending.1.formUnion(replaced); pending.2 += previousTimes
        let task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            await self.recalculateEdits()
        }
        editRecalculation = (task, pending.0, pending.1, pending.2)
    }

    private func recalculateEdits() async {
        guard let pending = editRecalculation else { return }
        editRecalculation = nil
        let ids = pending.retimed.union(pending.replaced)
        guard let snapshot else { return }
        for trip in snapshot.trips.trips where !ids.isDisjoint(with: trip.trip.photoIDs) {
            guard let open = try? await loadTrip(trip.trip.id, reloading: true), !open.workspace.isHistorical else { continue }
            if pending.retimed.isEmpty {
                // A place decision: only the moves into and out of those photos, on the trip's days.
                let routed = Set(open.workspace.photos.filter { photo in
                    ids.contains(photo.id) && photo.time.map { time in open.days.contains { $0.contains(time) } } == true
                }.map(\.id))
                if !routed.isEmpty { await queueRoutePass(tripID: trip.trip.id, photos: routed) }
            } else {
                // A time can move photos between days: the days they left and reached.
                let times = pending.previousTimes + open.workspace.photos.filter { ids.contains($0.id) }.compactMap(\.time)
                let touched = open.days.filter { day in times.contains { day.contains($0) } }
                guard !touched.isEmpty else { continue }
                if touched.count == 1, ids.count == 1 { await queueRoutePass(tripID: trip.trip.id, photos: ids, previousTimes: pending.previousTimes) }
                else { await queueRoutePass(tripID: trip.trip.id, days: touched) }
            }
        }
    }

    /// Queues the route work an edit needs, as the Mac's `recalculateSoon`: photos alone keep their own pass;
    /// with days queued too, the photos join as the days they are on and were on. Runs at once when no other
    /// work runs, else once it ends. Returns the job that started now, if any.
    @discardableResult
    private func queueRoutePass(tripID: UUID, days: [TripRecallDay] = [], photos: Set<UUID> = [], previousTimes: [Date] = [],
                                addsPositions: Bool = true) async -> UUID? {
        guard let trip = try? await loadTrip(tripID, reloading: true), !trip.workspace.isHistorical else { return nil }
        let photoTimes = Dictionary(trip.workspace.photos.compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
        var queuedDays = days, queuedPhotos = photos, times = previousTimes, adds = addsPositions
        switch queuedRoutePasses[tripID] {
        case .photos(let earlier, let earlierTimes)?: queuedPhotos.formUnion(earlier); times += earlierTimes
        case .days(let earlier, let keeps)?: queuedDays = TripWidePass.union(earlier, queuedDays); adds = adds || !keeps
        case nil: break
        }
        queuedRoutePasses[tripID] = QueuedRoutePass.merging(days: queuedDays, photos: queuedPhotos, previousTimes: times,
            addsPositions: adds, photoTimes: photoTimes, tripDays: trip.days)
        guard job == nil else { return nil }
        return await runQueuedRoutePass()
    }

    /// Starts the first queued route pass, once no other work runs.
    @discardableResult
    private func runQueuedRoutePass() async -> UUID? {
        guard job == nil, let session, let (tripID, pass) = queuedRoutePasses.first else { return nil }
        queuedRoutePasses[tripID] = nil
        let title = snapshot?.trips.trips.first { $0.trip.id == tripID }?.trip.title
        var scope = RouteScope()
        switch pass {
        case .photos(let photos, let times): scope.photoIDs = photos; scope.previousTimes = times
        case .days(let days, let keeps): scope.unroutedOn = days; scope.keepsAirports = keeps
        }
        let roads = await OpenStreetMapAreaSource.currentWithin().withoutPublicServer()
        return try? startRoutePass(session: session, tripID: tripID, title: title, scope: scope, roads: roads).jobID
    }

    /// What a calculation of a part of the trip says when it ends (`ArchiveStore.analyzeSelectedTrip`).
    private static func partStatus(_ scope: RouteScope) -> String {
        if !scope.photoIDs.isEmpty { return String(localized: "고친 사진의 경로를 다시 찾았습니다") }
        if let day = scope.day { return String(localized: "\(String(describing: day.number))일차 경로를 다시 찾았습니다") }
        return String(localized: "\(String(describing: scope.unroutedOn.map { String(localized: "\($0.number)일차") }.joined(separator: "·"))) 경로를 다시 찾았습니다")
    }

    /// The Mac's `refine`: everything after the moves.
    private func refine(session: LibrarySession, tripID id: UUID, scope: RouteScope, steps: RouteCalculationSteps, startedOn: UUID?,
                        ownAnalysis: UUID?, roads source: OpenStreetMapAreaSource, places placeSource: PlaceStoreSource, readsScenes: Bool,
                        show: @escaping @Sendable (RouteCalculationSteps, RouteCalculationSteps.Step, String?, Int?, Int?) -> Void) async throws -> String {
        var steps = steps
        var phases = PhaseTrace("analyze refine")
        let wholeTrip = scope.wholeTrip, day = scope.day, photoIDs = scope.photoIDs, unroutedOn = scope.unroutedOn
        if steps.position(of: .analysis) == nil { show(steps, .regionalRoads, nil, nil, nil) }
        // Whether photos wait to be read is known once the moves are, so the count of steps holds from here.
        var readsScenes = readsScenes
        let wanted = steps.position(of: .scenes) != nil && readsScenes ? (try? await session.photosToReadForMoves(tripID: id)) ?? [] : []
        if wanted.isEmpty { steps.skip(.scenes) }
        // The store file holds stops and lines: the rides and bus lines read it. The pack is fetched beside the road work.
        let places = placeSource.store
        async let placesFetched = placeSource.prepared(for: id, in: session)
        // After photos taken out or put back: only the moves of those days that have no road now.
        let unrouted: Set<UUID>? = unroutedOn.isEmpty ? nil : try await session.movesWithoutRoad(tripID: id, on: unroutedOn)
        // The trip's days as the itinerary shows them: a ride or a landmark visit never spans two.
        let shown = try? await loadTrip(id, reloading: true)
        let knownDays = shown?.days.map(\.interval) ?? []
        phases.step("scenes to read, moves without road, trip load")
        if !placeSource.answers { steps.skip(.placeNames) }
        if !placeSource.answers || knownDays.isEmpty { steps.skip(.landmarks) }
        var osmFailures = 0
        if wholeTrip {
            let current = steps
            let doing: String? = source.store != nil ? String(localized: "오프라인 지도에서 도로·철도 자료 꺼내는 중")
                : source.allowsPublicServer || source.pack != nil ? nil : String(localized: "보관함에 있는 지도로 찾는 중")
            show(current, .mapData, doing, nil, nil)
            let fetched = try await session.fetchOpenStreetMapAreas(tripID: id, source: source) { done, total in
                guard total > 0 else { return }
                show(current, .mapData, doing, min(done + 1, total), total)
            }
            // Areas left out because the public server is turned off are not failures: their hops are drawn unconfirmed.
            osmFailures = source.allowsPublicServer ? fetched.failed : 0
        } else if case let part = source.withoutPublicServer(), part.answersWithoutPublicServer {
            // A day or some photos: only what the offline map and the hosted road pack hold around those moves,
            // never the public server. Optional: the routes are worked out with whatever is kept.
            show(steps, .regionalRoads, part.store != nil ? String(localized: "오프라인 지도에서 지도 자료 꺼내는 중") : String(localized: "도로 지도 받는 중"), nil, nil)
            do {
                _ = try await session.fetchOpenStreetMapAreas(tripID: id, restrictingTo: photoIDs.isEmpty ? day : nil,
                    usingPhotos: photoIDs, movements: unrouted, source: part)
            } catch is CancellationError { throw CancellationError() } catch {}
        }
        phases.step("map data (areas fetched)")
        let routing = try await session.routingSnapshot()
        phases.step("routing snapshot")
        show(steps, .regionalRoads, nil, nil, nil)
        let plan = try await session.prepareRegionalRecallRoadRouting(tripID: id, preferredDatasetID: nil,
            restrictingTo: photoIDs.isEmpty ? day : nil, usingPhotos: photoIDs, movements: unrouted)
        phases.step("road plan")
        // What the photos at either end of every move show, read by the local model behind every step below;
        // none of them waits for it, and its line shows once the routes are drawn.
        let sceneSteps = steps, sceneGate = SceneGate()
        let sceneDays = shown?.days ?? []
        async let sceneRun = wanted.isEmpty ? nil : session.readPhotoScenesKeepingOutcomes(wanted, tripID: id,
            days: sceneDays, places: placeSource.store, ask: Self.sceneReader) { done, total in
            if let shown = sceneGate.note(min(done + 1, total), total) { show(sceneSteps, .scenes, nil, shown.done, shown.total) }
        }
        // Matches the hops of the plan to streets, source by source (the Mac's `matchRoads`).
        let assignments = plan.assignments
        var pending = Set(assignments.map { $0.task.id })
        let assignedSources = Set(assignments.flatMap(\.datasetIDs))
        let totalAttempts = max(1, assignments.reduce(0) { $0 + $1.datasetIDs.count })
        var completedAttempts = 0
        for datasetID in plan.datasetOrder where assignedSources.contains(datasetID) {
            let scheduled = assignments.filter { $0.datasetIDs.contains(datasetID) }
            let requests = scheduled.filter { pending.contains($0.task.id) }.map(\.task)
            completedAttempts += scheduled.count - requests.count
            let batch = LibrarySession.roadBatchLimit
            for offset in stride(from: 0, to: requests.count, by: batch) {
                try Task.checkCancellation()
                let end = min(offset + batch, requests.count)
                show(steps, .regionalRoads, nil, completedAttempts, totalAttempts)
                let slice = Array(requests[offset..<end])
                let proposals = try await session.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: slice)
                for proposal in proposals {
                    guard let task = slice.first(where: { $0.movementID == proposal.movementID && $0.mode == proposal.mode }) else { continue }
                    if proposal.unknownReason == nil,
                       proposal.options.contains(where: { $0.path.feasibleUnderProfile == true }),
                       routing.review(for: proposal.id) == nil || routing.review(for: proposal.id)?.pathID != nil {
                        pending.remove(task.id)
                    }
                }
                completedAttempts += end - offset
            }
        }
        phases.step("road matching (\(totalAttempts) attempts; \(RoadMatchTiming.report()))")
        // Received photos are placed without the model here; it is asked once the routes are drawn.
        if wholeTrip { try await Self.estimateReceivedPhotos(session, tripID: id, readsScenes: false, steps: steps, show: show) }
        phases.step("received photos")
        // The new analysis left the roads of the owner's walks, drives and rides behind; they are found again here.
        let owned = steps
        show(owned, .ownerRoads, nil, nil, nil)
        _ = try await session.proposeMissingOwnerRoads(tripID: id, pullingFrom: source.store) { done, total in
            show(owned, .ownerRoads, nil, done, total)
        }
        phases.step("owner roads")
        // The trip's journeys, each navigated from anchor to anchor and cut back into its hops.
        // Only when the whole trip is computed: a part keeps the slices of every unchanged hop.
        func drawJourneys(on step: RouteCalculationSteps.Step, of steps: RouteCalculationSteps, doing: String? = nil) async throws -> Bool {
            guard wholeTrip, let journeys = try await session.beginRouteFirstRoads(tripID: id) else { return false }
            show(steps, step, doing, nil, nil)
            do {
                while true {
                    try Task.checkCancellation()
                    let advanced = try await session.advanceRouteFirstRoads(journeys)
                    if advanced.summary != nil { break }
                    show(steps, step, doing, advanced.done, advanced.total)
                }
            } catch { await session.endRouteFirstRoads(journeys); throw error }
            return true
        }
        if try await !drawJourneys(on: .routeFirst, of: steps) { steps.skip(.routeFirst) }
        phases.step("journeys")
        let recallDays = shown?.days ?? []
        let days = recallDays.map(\.interval)
        if days.isEmpty { steps.skip(.landmarks) }
        let rails = steps
        show(rails, .railLines, nil, nil, nil)
        // A day or some photos: the days they are on (and, for a retime, came from), or the whole trip when not known.
        let changedDays: [TripRecallDay]? = wholeTrip ? nil : day.map { [$0] } ?? (unroutedOn.isEmpty ? nil : unroutedOn) ?? shown.flatMap { trip in
            let times = trip.workspace.photos.filter { photoIDs.contains($0.id) }.compactMap(\.time) + scope.previousTimes
            let days = trip.days.filter { day in times.contains(where: day.contains) }
            return days.isEmpty ? nil : days
        }
        // The other days' rides went along with their unchanged moves only when the trip's last whole pass covers this
        // analysis; else every ride and airport is looked for now.
        let ridesOn = shown?.workspace.analysis?.id
        let passScope = TripWidePass.scope(tripWidePasses[id], wholeTrip: wholeTrip, startedOn: startedOn, analyzed: ownAnalysis,
            ridesOn: ridesOn, days: changedDays, keepsAirports: !unroutedOn.isEmpty && scope.keepsAirports)
        let rideMoves = passScope.rideDays.flatMap { days in shown?.workspace.analysis.map { LibrarySession.movementIDs(of: $0, overlapping: days) } }
        _ = try await session.inferRecallRailLines(tripID: id, scene: nil, days: recallDays, places: places, moves: rideMoves) { done, total in
            show(rails, .railLines, nil, done, total)
        }
        // A road hop a Timeline bus segment covers is named by the bus line along its road.
        phases.step("rail lines")
        _ = try await session.inferRecallBusLabels(tripID: id, places: places)
        phases.step("bus labels")
        var named = PlaceStoreSource.Prepared(store: places, complete: places != nil)
        if placeSource.answers {
            let naming = steps
            show(naming, .placeNames, placeSource.pack != nil ? String(localized: "장소 이름 받는 중") : nil, nil, nil)
            // A day or some photos: only the estimated positions of the affected days' photos are named again.
            let times = Dictionary((shown?.workspace.photos ?? []).compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
            let estimated = (shown?.placements.estimates ?? [:]).filter { entry in
                guard let changedDays else { return true }
                return times[entry.key].map { time in changedDays.contains { $0.contains(time) } } == true
            }.map(\.value)
            phases.step("place names: estimates to name \(estimated.count)")
            do { _ = try await placesFetched } catch is CancellationError { throw CancellationError() } catch {}
            phases.step("place names: place source fetched")
            named = try await placeSource.prepared(for: id, in: session, extra: estimated)
            phases.step("place names: place source prepared")
            if placeSource.pack != nil { show(naming, .placeNames, nil, nil, nil) }
            if passScope.collectsAirports { _ = try await session.collectOfflineAirports(tripID: id, places: named.store) }
            phases.step("place names: airports collected")
            _ = try await session.nameOfflinePlaces(tripID: id, places: named.store, extra: estimated) { done, total in
                show(naming, .placeNames, nil, done, total)
            }
        }
        phases.step("place names")
        // Every ride of this analysis is looked for now, and the airports hold unless they could not be collected.
        if let ridesOn, case let now = try await session.tripWorkspace(tripID: id), now.analysis?.id == ridesOn, !now.isAnalysisStale {
            tripWidePasses[id] = TripWidePass(analysisID: ridesOn, airportsHold: !passScope.collectsAirports || (named.store != nil && named.complete))
        }
        if !days.isEmpty {
            let found = steps
            if placeSource.answers { show(found, .landmarks, nil, nil, nil) }
            _ = try await session.recognizeLandmarkVisits(tripID: id, places: named.store, days: days) { done, total in
                show(found, .landmarks, nil, done, total)
            }
        }
        phases.step("landmark visits")
        if let pack = placeSource.pack { Task.detached(priority: .utility) { pack.prune() } }
        // The routes are drawn. Now the photo reading: once it is done, only the moves of the photos it found
        // something in are matched again, and the questions that wait for the model are asked.
        if !wanted.isEmpty {
            let last = sceneGate.open()
            show(sceneSteps, .scenes, nil, last?.done ?? 0, last?.total ?? wanted.count)
        }
        // A model that stopped answering, or a reading that failed, is not asked again below; the routes drawn stand.
        do { if try await sceneRun?.stalled == true { readsScenes = false } }
        catch is CancellationError { throw CancellationError() }
        catch { readsScenes = false }
        let seen = wanted.isEmpty ? [] : Set(try await session.photoScenes(ids: Set(wanted)).filter { !$0.value.isEmpty && $0.value != "other" }.keys)
        phases.step("scene reading wait")
        var reanalyzed = false, reanalyzedTo: UUID?
        if readsScenes, wholeTrip {
            let before = try await session.tripWorkspace(tripID: id).analysis?.id
            // Counted once already, at its place among the routes: here its line carries no number.
            var late = sceneSteps
            late.skip(.receivedPhotos)
            try await Self.estimateReceivedPhotos(session, tripID: id, readsScenes: true, steps: late, show: show)
            // Placing a received photo analysed the trip again: its roads and journeys follow the new analysis.
            if let after = try await session.tripWorkspace(tripID: id).analysis?.id, after != before {
                reanalyzed = true; reanalyzedTo = after
                _ = try await session.proposeMissingOwnerRoads(tripID: id, pullingFrom: source.store)
                _ = try await drawJourneys(on: .scenes, of: sceneSteps, doing: String(localized: "받은 사진을 넣은 여정 다시 맞추는 중"))
            }
        }
        // What a read photo says changes a road only through the ride it shows: the hops those photos were taken
        // at or during are looked at again for a train. A trip analysed again has new hops, and all are looked at.
        if !seen.isEmpty || reanalyzed {
            show(sceneSteps, .scenes, String(localized: "읽은 사진의 이동 다시 찾는 중"), nil, nil)
            _ = try await session.inferRecallRailLines(tripID: id, scene: readsScenes ? Self.sceneReader : nil,
                days: recallDays, places: places, touching: reanalyzed ? nil : seen)
            if let reanalyzedTo, let pass = tripWidePasses[id], case let now = try await session.tripWorkspace(tripID: id),
               now.analysis?.id == reanalyzedTo, !now.isAnalysisStale {
                tripWidePasses[id] = TripWidePass(analysisID: reanalyzedTo, airportsHold: pass.airportsHold)
            }
        }
        phases.step("rides after scenes")
        if !wholeTrip {
            var status = Self.partStatus(scope)
            if !photoIDs.isEmpty, let live = try? await loadTrip(id, reloading: true) {
                var seenRows = Set<UUID>()
                let rows = photoIDs.flatMap { PhotoRouteUsage(photoID: $0, in: live.workspace).intervals }.filter { seenRows.insert($0.id).inserted }
                let gaps = rows.filter { $0.kind == .gap }.count
                if gaps > 0 { status += String(localized: " · 미확인 연결 \(String(describing: gaps))곳") }
            }
            if !plan.missingNetworkMovementIDs.isEmpty { status += String(localized: " · 지도가 없는 이동 \(String(describing: plan.missingNetworkMovementIDs.count))곳") }
            noteLacksMaps(id, osmFailures > 0 || !plan.missingNetworkMovementIDs.isEmpty)
            return status
        }
        var status = String(localized: "경로를 다시 찾았습니다")
        if osmFailures > 0 { status += String(localized: " · 지도 \(String(describing: osmFailures))곳은 받지 못했습니다") }
        if !plan.warnings.isEmpty { status += String(localized: " · 읽지 못한 지도 \(String(describing: plan.warnings.count))곳은 빼고 그렸습니다") }
        if !plan.missingNetworkMovementIDs.isEmpty { status += String(localized: " · 지도가 없는 이동 \(String(describing: plan.missingNetworkMovementIDs.count))곳") }
        noteLacksMaps(id, osmFailures > 0 || !plan.missingNetworkMovementIDs.isEmpty)
        return status
    }

    /// Moves left on a straight line for want of a map: the size of fetching their areas is offered once per trip
    /// while trailbackd runs (`ArchiveStore.offerMapDataOnce`): job.done says `offersMapData`, and the UI then asks
    /// `maps.estimate` with `quietly`.
    private func noteLacksMaps(_ tripID: UUID, _ lacks: Bool) {
        if lacks, mapDataOfferedTripIDs.insert(tripID).inserted { mapDataOffers.insert(tripID) }
    }
    private func takeMapDataOffer(_ tripID: UUID) -> Bool { mapDataOffers.remove(tripID) != nil }

    /// 여행 > 지도 받기… (`ArchiveStore.estimateMapData`): which map areas the trip still lacks and what fetching them
    /// would take; nothing is sent to the public server yet. Areas the offline map or the hosted pack holds are taken
    /// at once (`jobID`); the rest waits on the owner as `question` (the Mac's confirmation, answered by
    /// `maps.fetch` with `publicServer`). `quietly`, as the offer after a route run: nothing is said when there is
    /// nothing to fetch; `asks` false when the trip screen is not showing, as the Mac waits for it.
    private func estimateMapData(_ input: MapsEstimateParams) async throws -> MapsEstimate {
        let session = try openSession()
        let quietly = input.quietly ?? false
        let source = await OpenStreetMapAreaSource.currentWithin().forEstimate(ownerAsked: !quietly)
        // A drive that has not answered (or refused) says so first, as `noteStoreBlock` does.
        var result = MapsEstimate(status: source.block.map { OfflineStoreAccess.line($0) })
        let estimate: OpenStreetMapFetchEstimate?
        do { estimate = try await session.openStreetMapFetchEstimate(tripID: input.tripID, source: source) }
        catch {
            if quietly { return result }
            return MapsEstimate(status: String(localized: "필요한 지도를 알아보지 못했습니다") + " · " + OwnerErrorText(error).message)
        }
        guard let estimate, estimate.areas > 0 else {
            if !quietly {
                result.status = estimate == nil ? String(localized: "경로 다시 찾기를 한 번 마치면 필요한 지도를 알 수 있습니다")
                    : String(localized: "이 여행에 필요한 지도는 모두 받아 두었습니다")
            }
            return result
        }
        switch source.step(for: estimate, asks: !quietly || (input.asks ?? true), unprompted: quietly) {
        case .notConnected: if !quietly, source.block == nil { result.status = String(localized: "오프라인 지도가 연결되어 있지 않습니다") }
        case .notOffline: if !quietly { result.status = String(localized: "이 여행에 남은 지도는 오프라인 지도에 없습니다") }
        case .take(let thenAsk): result.jobID = try startMapFetch(tripID: input.tripID, publicServer: false, thenAsk: thenAsk, quietly: quietly).jobID
        case .ask: result.question = MapQuestion(estimate)
        case .wait: break
        }
        return result
    }

    /// The words and file kinds of the Mac's open and save panels, for the UI's own dialog: 보관함 백업 (`backup`),
    /// 여행 보내기 (`tripExport`, needs tripID), 여행 받기 (`tripImport`), 위치 기록 가져오기 (`evidence`).
    private func filePanel(_ input: FilePanelParams) async throws -> FilePanel {
        switch input.kind {
        case "backup":
            let session = try openSession()
            return FilePanel(title: String(localized: "보관함 백업"),
                message: String(localized: "사진 정보와 미리보기를 백업합니다. 외부 폴더의 원본 사진은 별도로 백업해야 합니다."),
                suggestedName: String(localized: "\(String(describing: session.manifest.title)) 백업") + ".\(AppIdentity.libraryExtension)",
                extensions: [AppIdentity.libraryExtension], saves: true)
        case "tripExport":
            guard let tripID = input.tripID else { throw ServiceError.invalidParams("tripID is needed for tripExport") }
            let trip = try await loadTrip(tripID, reloading: false).workspace.revision.trip
            return FilePanel(title: String(localized: "여행 보내기"),
                message: String(localized: "경로, 장소, 사진 분석과 보기용 사진(긴 변 \(String(describing: LibrarySession.viewingLongSide))px)을 한 파일에 담습니다. 이 여행에 연결한 위치 기록 파일(GPX·타임라인)은 여행 기간 밖의 기록까지 통째로 들어갑니다. 원본 사진은 들어가지 않습니다."),
                suggestedName: trip.title + "." + LibrarySession.tripPackageExtension,
                extensions: [LibrarySession.tripPackageExtension], saves: true)
        case "tripImport":
            // Files sent before the rename still have the earlier extension.
            return FilePanel(title: String(localized: "여행 받기"),
                message: String(localized: "다른 Trailback에서 보낸 여행 파일을 이 보관함에 넣습니다. 경로를 다시 계산하지 않고 그대로 보여 줍니다."),
                suggestedName: nil, extensions: LibrarySession.tripPackageExtensions, saves: false)
        case "evidence":
            return FilePanel(title: String(localized: "위치 기록 가져오기"),
                message: String(localized: "GPX 또는 Google Timeline JSON을 가져옵니다. 원본 파일과 사진은 바꾸지 않습니다."),
                suggestedName: nil, extensions: ["json", "gpx"], saves: false)
        default:
            throw ServiceError.invalidParams("Unknown panel kind \(input.kind)")
        }
    }

    /// One piece of library work as a job, as the Mac's `perform`: `activity` first, `work` gives the status line
    /// (and fills the rest of job.done); a stop says 멈췄습니다, a failure is titled `failureTitle`.
    func startWork(activity: String, cancellable: Bool = true, failureTitle: String? = nil,
                           _ work: @escaping @Sendable (LibrarySession, _ show: @escaping @Sendable (String, Double?) -> Void,
                                                        _ done: inout JobDone) async throws -> Void) throws -> JobStarted {
        let session = try openSession()
        guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
        pauseWatch()
        let id = UUID(), notify = self.notify
        @Sendable func send<P: Encodable & Sendable>(_ method: String, _ params: P) {
            if let data = try? RPC.encoder.encode(RPC.Notification(method: method, params: params)) { notify(data) }
        }
        @Sendable func show(_ activity: String, _ fraction: Double?) {
            // Once the owner pressed 멈추기 the line stays 멈추는 중 until the job ends.
            guard !Task.isCancelled else { return }
            send("job.progress", JobProgress(jobID: id, activity: activity, help: nil, fraction: fraction, canCancel: cancellable))
        }
        show(activity, nil)
        let task = Task {
            var done = JobDone(jobID: id, outcome: "done", status: nil, failure: nil, report: nil)
            do {
                try await work(session, show, &done)
            } catch is CancellationError {
                done = JobDone(jobID: id, outcome: "cancelled", status: PhotoImportText.cancelled, failure: nil, report: nil)
            } catch {
                let text = OwnerErrorText(error)
                FileHandle.standardError.write(Data("job failed: \(failureTitle): \(error)\n".utf8))
                // A service error already carries the words for the owner.
                let message = (error as? ServiceError)?.message ?? text.message
                done = JobDone(jobID: id, outcome: "failed", status: message, failure: JobFailure(message: message,
                               suggestion: (error is ServiceError || text.suggestion.isEmpty) ? nil : text.suggestion, title: failureTitle,
                               technical: (error as? ServiceError)?.technical ?? text.technical,
                               recovery: (error as? ServiceError)?.recovery ?? OwnerErrorWords.recovery(text.recovery)), report: nil)
            }
            await self.endJob(id)
            send("job.done", done)
        }
        job = (id, task); jobActivity = activity; Breadcrumb.shared.job(activity)
        return JobStarted(jobID: id)
    }

    /// The text of a "busy" refusal: which job is running, so the owner knows what to wait for or stop.
    func busyMessage() -> String {
        let base = String(localized: "다른 작업이 끝난 뒤 다시 시도하세요.")
        guard let activity = jobActivity, !activity.isEmpty else { return base }
        return base + " (" + activity + ")"
    }

    /// 위치 기록 가져오기 (`ArchiveStore.importTimeEvidenceIntoOpenTrip`): a GPX or Google Timeline file joins the
    /// library and, with `tripID` (a trip open, not a past version), that trip's location records. job.done then says
    /// `analyzesTrip` when the trip's route is to be worked out again, as the Mac starts it after the import
    /// (`analyzeTripAfterCurrentWork`): the UI calls trip.analyze, which may ask before sending.
    private func startEvidenceImport(_ input: EvidenceImportParams) async throws -> JobStarted {
        var trip: TravelTrip?
        if let tripID = input.tripID {
            let workspace = try await loadTrip(tripID, reloading: false).workspace
            trip = workspace.isHistorical ? nil : workspace.revision.trip
        }
        let file = URL(fileURLWithPath: input.path), openTrip = trip
        return try startWork(activity: String(localized: "위치 기록 읽는 중…"), cancellable: false) { session, _, done in
            let source = try await session.importEvidence(at: file)
            if let trip = openTrip, !trip.evidenceSourceIDs.contains(source.id) {
                _ = try await session.saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end,
                    timeZoneID: trip.timeZoneID, photoIDs: trip.photoIDs, evidenceSourceIDs: trip.evidenceSourceIDs + [source.id])
            }
            done.evidenceID = source.id
            if let trip = openTrip {
                done.status = String(localized: "위치 기록 \(String(describing: source.pointCount))개를 이 여행에 더했습니다")
                let now = try await session.tripWorkspace(tripID: trip.id)
                if !now.isHistorical, now.analysis == nil || now.isAnalysisStale { done.analyzesTrip = trip.id }
            } else {
                done.status = String(localized: "위치 기록 \(String(describing: source.pointCount))개를 보관함에 가져왔습니다 · 여행 편집에서 여행에 더할 수 있습니다")
            }
        }
    }

    /// 여행 보내기 (`ArchiveStore.exportOpenTrip`): the trip with its routes, places and photo readings and a viewing copy
    /// of each photo, in one file another Trailback library takes in without working it out again.
    private func startTripExport(_ input: TripExportParams) async throws -> JobStarted {
        _ = try await loadTrip(input.tripID, reloading: false)
        let destination = URL(fileURLWithPath: input.path), tripID = input.tripID
        return try startWork(activity: String(localized: "여행 파일 만드는 중…")) { session, show, done in
            let written = try await session.exportTrip(tripID, to: destination) { made, total in
                show(String(localized: "보기용 사진 만드는 중 · \(String(describing: made))/\(String(describing: total))장"),
                     total > 0 ? Double(made) / Double(total) : nil)
            }
            let size = ByteCountFormatter.string(fromByteCount: written.bytes, countStyle: .file)
            var status = String(localized: "여행 파일을 만들었습니다: \(String(describing: destination.lastPathComponent)) · \(String(describing: size))")
            if written.photosWithoutOriginal > 0 { status += String(localized: " · 원본이 없는 사진 \(String(describing: written.photosWithoutOriginal))장은 작은 미리보기로 넣었습니다") }
            done.status = status
        }
    }

    /// 여행 받기 (`ArchiveStore.importTripFile`): a trip file comes in as its sender worked it out; job.done gives
    /// `tripID` for the UI to open it on the trip screen.
    private func startTripImport(_ path: String) throws -> JobStarted {
        let file = URL(fileURLWithPath: path)
        return try startWork(activity: String(localized: "여행 받는 중…"), cancellable: false) { session, _, done in
            let summary = try await session.importTrip(from: file)
            done.tripID = summary.tripID
            done.status = String(localized: "\(String(describing: summary.title)) 여행을 받았습니다 · 사진 \(String(describing: summary.photoCount))장")
        }
    }

    /// 보관함 백업 (`ArchiveStore.backup`): the library's records and previews; the photos in outside folders are not copied.
    private func startBackup(_ path: String) throws -> JobStarted {
        let destination = URL(fileURLWithPath: path)
        return try startWork(activity: String(localized: "보관함 백업 중…"), failureTitle: String(localized: "백업하지 못했습니다")) { session, _, done in
            try await session.backup(to: destination)
            done.status = String(localized: "보관함 백업을 만들었습니다: \(String(describing: destination.lastPathComponent))")
        }
    }

    /// The take of 지도 받기 (`ArchiveStore.takeMapData`), as a job: the trip's missing areas from the offline map and
    /// the hosted pack, and from the public server only with `publicServer` (the 받기 of the question) and when
    /// Settings allow it. With `thenAsk`, job.done carries `question` for whatever is still missing afterwards.
    /// `quietly`, as the offer after a route run, job.done has no status line: the run's own line stays.
    private func startMapFetch(tripID: UUID, publicServer: Bool, thenAsk: Bool, quietly: Bool) throws -> JobStarted {
        let session = try openSession()
        guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
        let id = UUID(), notify = self.notify
        @Sendable func send<P: Encodable & Sendable>(_ method: String, _ params: P) {
            if let data = try? RPC.encoder.encode(RPC.Notification(method: method, params: params)) { notify(data) }
        }
        @Sendable func show(_ activity: String, _ fraction: Double?) {
            send("job.progress", JobProgress(jobID: id, activity: activity, help: nil, fraction: fraction, canCancel: true))
        }
        show(String(localized: "지도 준비 중…"), nil)
        let task = Task {
            var done: JobDone
            do {
                // 지도 받기… and the 받기 of its question are the owner's own asking; the offer after a run is not.
                let found = await OpenStreetMapAreaSource.currentWithin()
                let current = publicServer || !quietly ? found : found.holdingPublicServerWhileBlocked()
                var source = current
                source.allowsPublicServer = publicServer && current.allowsPublicServer
                var status: String? = current.block.map { OfflineStoreAccess.line($0) }
                var question: MapQuestion?
                if source.answersWithoutPublicServer || source.allowsPublicServer {
                    let doing = source.store == nil ? String(localized: "지도 받는 중") : String(localized: "오프라인 지도에서 지도 꺼내는 중")
                    show(doing + "…", nil)
                    let fetched = try await session.fetchOpenStreetMapAreas(tripID: tripID, source: source) { done, total in
                        show(String(localized: "\(String(describing: doing)) · \(String(describing: done))/\(String(describing: total))곳"),
                             total > 0 ? Double(done) / Double(total) : nil)
                    }
                    if quietly {
                    } else if !source.allowsPublicServer, fetched.hosted > 0 || (source.store == nil && fetched.skipped > 0) {
                        // Fetched from the hosted pack; what it could not give now is asked for again by the next run.
                        status = fetched.skipped > 0 ? String(localized: "지도 \(String(describing: fetched.added))곳을 받았습니다 · \(String(describing: fetched.skipped))곳은 다음에 다시 받습니다")
                            : String(localized: "지도 \(String(describing: fetched.added))곳을 받아 두었습니다")
                    } else if !source.allowsPublicServer {
                        status = fetched.local > 0 ? String(localized: "지도 \(String(describing: fetched.local))곳을 오프라인 지도에서 꺼내 두었습니다")
                            : String(localized: "이 여행에 남은 지도는 오프라인 지도에 없습니다")
                    } else if fetched.failed == 0, fetched.added > 0, fetched.local >= fetched.added {
                        status = String(localized: "지도 \(String(describing: fetched.added))곳을 오프라인 지도에서 꺼내 두었습니다")
                    } else {
                        status = fetched.failed > 0 ? String(localized: "지도 \(String(describing: fetched.added))곳을 받았습니다 · \(String(describing: fetched.failed))곳은 다음에 다시 받습니다")
                            : String(localized: "지도 \(String(describing: fetched.added))곳을 받아 두었습니다")
                    }
                    if thenAsk, current.allowsPublicServer,
                       let rest = try await session.openStreetMapFetchEstimate(tripID: tripID, source: current.afterTakingWithoutPublicServer()),
                       rest.networkAreas > 0 {
                        question = MapQuestion(rest)
                    }
                } else if current.block == nil {
                    // A drive that has not answered (or refused) has already said so.
                    status = String(localized: "오프라인 지도가 연결되어 있지 않습니다")
                }
                done = JobDone(jobID: id, outcome: "done", status: status, failure: nil, report: nil)
                done.question = question
            } catch is CancellationError {
                done = JobDone(jobID: id, outcome: "cancelled", status: PhotoImportText.cancelled, failure: nil, report: nil)
            } catch {
                let text = OwnerErrorText(error)
                done = JobDone(jobID: id, outcome: "failed", status: text.message, failure: JobFailure(message: text.message,
                               suggestion: text.suggestion.isEmpty ? nil : text.suggestion,
                               technical: text.technical, recovery: OwnerErrorWords.recovery(text.recovery)), report: nil)
            }
            await self.endJob(id)
            send("job.done", done)
        }
        job = (id, task)
        return JobStarted(jobID: id)
    }

    /// 사진 장면 읽기 in Settings, and what the local model (Ollama) can do now: `model` is the image-reading model
    /// photo reading uses (the owner's pick or gemma4:12b), else `problem` says why none ("unavailable": Ollama
    /// is not running; "noVisionModel": no image-reading model installed).
    func localAISettings() async -> LocalAISettings {
        var model: String?, problem: String?
        do { model = try await LocalPhotoPlaceJudge.visionModel() }
        catch let error as LocalPhotoPlaceJudge.JudgeError { problem = error == .noVisionModel ? "noVisionModel" : "unavailable" }
        catch { problem = "unavailable" }
        return LocalAISettings(sceneReading: LocalAIFeature.sceneReading.isOn(), model: model, problem: problem)
    }

    /// Saves the mode of one hop as the itinerary's mode menu does (`ArchiveStore.saveHopMode`, then
    /// `followSavedHopMode`): a mode, 기타 with the owner's name (`mode` "Unknown" and `name`), or `mode` nil for
    /// 모름으로 두기 / the automatic choice. Each save is a new revision, so ⌘Z saves the earlier choice again
    /// (`history`). A walk, drive or ride then gets its road from the kept map, and the hop is looked at again
    /// for a train and a bus line. `reverting`: a part of 자동 경로로 되돌리기, which says so on the status line.
    private func setHopMode(_ input: HopModeParams) async throws -> HopModeResult {
        let session = try openSession()
        let mode = try input.mode.map { raw in
            guard let mode = TravelMode(rawValue: raw) else { throw ServiceError.invalidParams("Unknown mode \(raw)") }
            return mode
        }
        let other = mode == .unknown ? input.name.flatMap(RecallOtherMode.normalized) : nil
        guard mode != .unknown || other != nil else { throw ServiceError.invalidParams("기타 needs a name") }
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard let analysisID = trip.workspace.analysis?.id else { throw ServiceError(kind: "invalidTrip", message: String(localized: "먼저 이동 구간을 분석하세요.")) }
        let tripID = input.tripID, movementID = input.movementID
        let title = other ?? mode.map { RecallUnknownHopText.choiceTitle($0) } ?? "자동 선택"
        let reason = other != nil ? RecallOtherMode.reason : mode != nil ? "일정의 구간에서 직접 고른 이동 수단" : "동선 수정 이력에서 자동 선택으로 되돌림"
        var now = try await session.reviewTripMove(tripID: tripID, analysisID: analysisID, movementID: movementID,
            decision: mode == nil ? .unreviewed : .accepted, title: title, mode: mode ?? .unknown, reason: reason)
        if now == nil {
            // The trip is being worked out again: its new analysis takes the choice along when it stands.
            if let running = job?.task { await running.value }
            now = try await session.carryTripMoveReview(tripID: tripID, analysisID: analysisID, movementID: movementID)
        }
        // Named after the step the owner took: a part of 자동 경로로 되돌리기, else the choice or 모름으로 두기.
        var status = mode.map { mode in
            let words = mode == .unknown && other != nil ? RecallOtherMode.text(other) : RecallUnknownHopText.choiceTitle(mode)
            return String(localized: "이 이동을 \(String(describing: words))(으)로 저장했습니다")
        } ?? (input.reverting == true ? String(localized: "이 이동을 자동 경로로 되돌렸습니다") : String(localized: "이 이동을 모름으로 두었습니다"))
        if let now {
            // The road of a walk, drive or ride, from the kept map and the offline map, never the public server.
            if let mode, [.walking, .road, .cycling].contains(mode) {
                do {
                    let road = try await session.proposeOwnerRoad(tripID: tripID, movementID: now,
                        pullingFrom: await OpenStreetMapAreaSource.currentWithin().store)
                    if road == nil {
                        status = String(localized: "이 이동을 \(String(describing: RecallUnknownHopText.choiceTitle(mode)))(으)로 저장했습니다 · 저장한 지도로는 경로를 잇지 못해 미확인으로 둡니다")
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { status = String(localized: "고른 수단으로 이 구간의 길을 맞추지 못했습니다") }
            }
            // Only the saved hop is looked at for a train again: the rest of the trip keeps its lines.
            let places = await Self.routePlaceSource().store
            _ = try? await session.inferRecallRailLines(tripID: tripID, scene: Self.mayReadScenesNow ? Self.sceneReader : nil,
                days: trip.days, places: places, moves: [now])
            _ = try? await session.inferRecallBusLabels(tripID: tripID, places: places)
        }
        snapshot = try? await session.snapshot(); opened[tripID] = nil
        let reviews = snapshot?.trips.reviews ?? []
        let analysis = try await session.tripWorkspace(tripID: tripID).analysis?.id ?? analysisID
        let history = HopModeHistory(reviews: reviews, candidateID: now ?? movementID, analysisID: analysis)
        return HopModeResult(status: status, movementID: now ?? movementID,
            history: history.entries.map { HopModeEntry(mode: $0.mode?.rawValue, name: $0.name, savedAt: $0.savedAt) })
    }

    /// 사진 폴더 다시 연결 (`ArchiveStore.relink`): the folder the owner picked now holds the source's originals.
    /// Every recorded file found there is checked against its saved size and hash first; photos not found
    /// stay in the library. A Mac library opened here finds its folders this way when the drive is mounted elsewhere.
    private func relinkSource(_ input: RelinkParams) async throws -> RelinkResult {
        let session = try openSession()
        guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
        let count = try await session.relink(sourceID: input.sourceID, to: URL(fileURLWithPath: input.path, isDirectory: true))
        snapshot = try? await session.snapshot(); opened = [:]; editorCatalog = nil
        return RelinkResult(status: String(localized: "사진 폴더를 다시 연결했습니다 · 저장된 파일 \(String(describing: count))개 일치"), matched: count)
    }

    /// The model asked while 사진 장면 읽기 stays on (`ArchiveStore.sceneReader`).
    static let sceneReader: LocalAIAsker = LocalAIAsk.whileOn(.sceneReading)
    /// 사진 장면 읽기 is on and memory allows automatic model work (`ArchiveStore.mayReadScenesNow`).
    static var mayReadScenesNow: Bool {
        LocalAIFeature.sceneReading.isOn() && !AIResourceExecutionMode.automatic.shouldCancel(for: AIHostResources.current().pressure)
    }

    /// Photos someone else sent after the trip, placed at the time and place they borrow from the traveller's
    /// own photos of the same scene (`ArchiveStore.estimateReceivedPhotos`, whole trip). The local model chooses
    /// among the trip's places only with `readsScenes`.
    private static func estimateReceivedPhotos(_ session: LibrarySession, tripID: UUID, readsScenes: Bool, steps: RouteCalculationSteps,
                                               show: @escaping @Sendable (RouteCalculationSteps, RouteCalculationSteps.Step, String?, Int?, Int?) -> Void) async throws {
        show(steps, .receivedPhotos, nil, nil, nil)
        let model = readsScenes ? try? await LocalPhotoPlaceJudge.visionModel() : nil
        let questioner = model.map { model in
            let local = SharedPhotoQuestioner.local(model: model)
            return SharedPhotoQuestioner(model: model) { photo, candidates in
                LocalAIFeature.sceneReading.isOn() ? await local.ask(photo, candidates) : nil
            }
        }
        let outcome: SharedPhotoRecoveryOutcome
        do {
            outcome = try await session.recoverSharedPhotos(tripID: tripID, questioner: questioner) { done, total in
                if total > 0 { show(steps, .receivedPhotos, nil, done, total) }
            }
        } catch is CancellationError { throw CancellationError() }
        // The trip changed meanwhile, or a thumbnail could not be read: the next run tries again; the route work goes on.
        catch { return }
        if outcome.pendingFeatures > 0 { return }
        if outcome.timesChanged > 0 || outcome.joined > 0 {
            show(steps, .receivedPhotos, String(localized: "받은 사진을 추정한 시각에 놓는 중"), nil, nil)
            _ = try await session.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        }
    }

    /// The scene line waits for the routes (`RouteStepGate` on the Mac): the reading's count is kept until then.
    final class SceneGate: @unchecked Sendable {
        private let lock = NSLock()
        private var isOpen = false
        private var last: (done: Int, total: Int)?
        /// Keeps the count; gives it back to show when the line is open.
        func note(_ done: Int, _ total: Int) -> (done: Int, total: Int)? {
            lock.lock(); defer { lock.unlock() }
            last = (done, total)
            return isOpen ? last : nil
        }
        func open() -> (done: Int, total: Int)? {
            lock.lock(); defer { lock.unlock() }
            isOpen = true
            return last
        }
    }

    private func endJob(_ id: UUID) async {
        if job?.id == id { job = nil; jobActivity = nil; Breadcrumb.shared.job(nil) }
        // Route work edits queued meanwhile runs once this ends (`ArchiveStore.recalculateSoon`).
        if !queuedRoutePasses.isEmpty { Task { await self.runQueuedRoutePass() } }
        // The photos changed: the library and every open trip are read again when next asked.
        opened = [:]; editorCatalog = nil
        if let session { snapshot = try? await session.snapshot() }
        startIdleReading()
    }

    /// The report as the Mac app's import window reads it, and the photo a first trip is proposed around.
    private func finishImport(_ report: ImportReport) async -> ImportSummary {
        if let session { snapshot = try? await session.snapshot() }
        let trips = snapshot?.trips.trips ?? []
        let unassigned = PhotoImportText.unassignedPhoto(report, trips: trips)
        return ImportSummary(imported: report.imported, unchanged: report.unchanged, deferred: report.deferred, changed: report.changed,
            failed: report.failed, unsupported: report.unsupported, withCaptureTime: report.withCaptureTime,
            withCoordinates: report.withCoordinates, withPreview: report.withPreview, issues: report.issues,
            examples: report.addedPhotoExamples, addedPhotoIDs: report.addedPhotoIDs, unassignedPhotoID: unassigned,
            // The first photos of a library with no trip go straight to a new trip over the period they span.
            opensNewTrip: report.issues.isEmpty && report.imported > 0 && trips.isEmpty && !(snapshot?.photos.isEmpty ?? true))
    }

    private func removeSource(_ sourceID: UUID) async throws -> DeletedTripResult {
        let session = try openSession()
        guard job == nil else { throw ServiceError(kind: "busy", message: busyMessage()) }
        let (snapshot, _) = try await currentSnapshot(refreshing: true)
        guard let source = snapshot.sources.first(where: { $0.id == sourceID }) else { throw ServiceError.notFound("Source \(sourceID)") }
        let result = try await session.removeSource(sourceID: sourceID)
        // A folder taken out stops being watched, and its approval no longer stays in the file.
        await watcher?.disable(sourceID)
        let watchKey = Self.watchKey(session)
        let approvals = Self.readApprovals()
        let kept = approvals.filter { $0.libraryKey != watchKey || $0.sourceID != sourceID }
        if kept.count != approvals.count { try? Self.writeApprovals(kept) }
        opened = [:]; editorCatalog = nil
        _ = try await currentSnapshot(refreshing: true)
        var answer = DeletedTripResult(deleted: true, status: PhotoImportText.removed(folder: source.record.name, photos: result.removedPhotoCount))
        // The trip on screen loses those photos: its route is worked out again without them (`analyzeTripAfterCurrentWork`).
        if let open = shownTripID, result.changedTripIDs.contains(open), let now = try? await loadTrip(open, reloading: true).workspace,
           !now.isHistorical, now.analysis == nil || now.isAnalysisStale { answer.analyzesTrip = open }
        return answer
    }

    // MARK: Photo info

    /// 사진 정보 as the Mac app's inspector shows it for a photo outside the open trip: the camera's reading,
    /// where its record puts it, its notices, 자세한 정보 in order, related files and earlier fixes.
    private func photoInfo(_ photoID: UUID) async throws -> PhotoInfoResult {
        let (snapshot, display) = try await currentSnapshot(refreshing: false)
        guard let photo = snapshot.photos.first(where: { $0.id == photoID }) else { throw ServiceError.notFound("Photo \(photoID)") }
        let temporal = snapshot.temporal
        let value = display.value(for: photo.id)
        let estimated = value?.basis == .inferred
        let captureLine = PhotoInfoText.wallTime(value?.localTimestamp)
            .map { PhotoInfoText.captureLine($0, isLocal: false, dayNumber: nil, estimated: estimated) } ?? String(localized: "촬영 시각 미확인")
        let location = temporal.locationRevision(for: photo.id)
        let position = temporal.mapPosition(for: photo)
        let place: String?
        if let anchor = location?.manualAnchor, !anchor.placeName.isEmpty { place = anchor.placeName }
        else if let coordinate = position.coordinate {
            if areaNames == nil, let session { areaNames = (try? await session.offlinePlaceNames()) ?? [:] }
            let rules = RecallReadingRows(airports: .none, areaNames: areaNames ?? [:], estimates: [:], impossible: [], onFlightPath: [], landmarks: nil)
            place = rules.areaName(at: coordinate).map { String(localized: "\(String(describing: $0)) 주변") }
        } else { place = String(localized: "위치 정보 없음") }
        let placeBasis = position.coordinate == nil ? nil : PhotoInfoText.positionBasis(position.basis, anchorIsEstimate: location?.manualAnchor?.isEstimate == true)
        let missing = snapshot.unavailablePhotoIDs.contains(photo.id)
        var notices: [InfoNotice] = []
        if missing {
            notices.append(InfoNotice(title: String(localized: "원본 연결 끊김"),
                detail: String(localized: "사진 폴더를 다시 연결하고 새로고침하세요. 저장된 사진 정보와 미리보기는 계속 볼 수 있습니다.")))
        }
        if snapshot.changedPhotoIDs.contains(photo.id) {
            notices.append(InfoNotice(title: String(localized: "원본 변경됨"),
                detail: String(localized: "저장된 정보와 미리보기는 이전에 가져온 사진 기준입니다. 다시 분석하기 전에 원본을 확인하세요.")))
        }
        if temporal.locationIsStale(for: photo.id) {
            notices.append(InfoNotice(title: String(localized: "시간이 바뀌어 위치를 다시 확인해야 합니다"), detail: nil))
        }
        // 자세한 정보, in the inspector's order.
        var details: [InfoRow] = []
        let parameters = temporal.clockParameters(for: photo.id)
        details.append(InfoRow(label: String(localized: "카메라에 기록된 시각"),
            value: PhotoInfoText.wallTime(photo.metadata.capturedAt) ?? String(localized: "촬영 날짜 없음"),
            detail: PhotoInfoText.cameraZone(photo.metadata.timezoneOffset)))
        if let time = try? CameraClock.resolve(photo.metadata, parameters: parameters) {
            details.append(InfoRow(label: "", value: PhotoInfoText.timeBasis(time, parameters: parameters), detail: nil))
        }
        if let location {
            if let estimate = location.estimate { details.append(InfoRow(label: String(localized: "위치를 정한 방법"), value: PhotoInfoText.estimateKind(estimate.kind), detail: nil)) }
            if let anchor = location.manualAnchor {
                details.append(InfoRow(label: anchor.isEstimate ? String(localized: "짐작한 위치") : String(localized: "직접 고른 위치"),
                    value: anchor.placeName.isEmpty ? (anchor.isEstimate ? String(localized: "앞뒤 사진 사이") : String(localized: "지도에서 고른 위치")) : anchor.placeName,
                    detail: anchor.reason.isEmpty ? nil : PhotoInfoText.placeReason(anchor.reason)))
            }
        }
        if let subjects = snapshot.subjectsByPhoto[photo.id], !subjects.isEmpty {
            details.append(InfoRow(label: String(localized: "사진 속 장소"), value: subjects.map(\.name).joined(separator: ", "), detail: nil))
        }
        if let description = snapshot.photoContentIndex.document(for: photo.id) {
            details.append(InfoRow(label: String(localized: "사진 설명"), value: description.text,
                detail: String(localized: "직접 확인한 AI 설명 · \(String(describing: description.reviewedAt.formatted(date: .abbreviated, time: .omitted)))")))
        }
        details.append(InfoRow(label: String(localized: "사진 크기"),
            value: String(localized: "\(String(describing: photo.metadata.width)) × \(String(describing: photo.metadata.height)) 픽셀"),
            detail: ByteCountFormatter.string(fromByteCount: Int64(photo.fingerprint.bytes), countStyle: .file)))
        let source = snapshot.sources.first { $0.id == photo.sourceID }
        let path = URL(fileURLWithPath: source?.resolvedPath ?? "").appendingPathComponent(photo.relativePath).path
        details.append(InfoRow(label: String(localized: "원본 파일"), value: Self.nativePath(path),
            detail: missing ? String(localized: "원본을 찾을 수 없음 · 마지막으로 알던 위치") : PhotoInfoText.label(photo.metadata.provenance)))
        let byID = snapshot.photosByID
        func related(_ title: String, _ ids: [UUID], _ detail: String) -> InfoRelated? {
            guard !ids.isEmpty else { return nil }
            return InfoRelated(title: title, detail: detail,
                photos: ids.prefix(12).compactMap { byID[$0].map { InfoRelatedPhoto(photoID: $0.id, relativePath: $0.relativePath) } },
                more: ids.count > 12 ? String(localized: "같은 내용의 사진 \(ids.count - 12)장 더 있음") : nil)
        }
        let relatedGroups = [
            related(String(localized: "함께 촬영한 파일"), snapshot.relationships.companionIDs(for: photo.id),
                    String(localized: "같은 폴더·파일명·카메라·촬영 시각으로 찾은 짝입니다. 원본은 각각 그대로입니다.")),
            related(String(localized: "파일 내용이 같은 사진"), snapshot.relationships.duplicateIDs(for: photo.id),
                    String(localized: "원본이나 연결 기록은 지우지 않았습니다."))].compactMap { $0 }
        let issue = photo.previewIssue.map { $0 == PhotoRecord.previewUnavailable ? String(localized: String.LocalizationValue($0)) : $0 }
        // 이전 고친 기록: newest first, times before places, as the inspector lists them.
        var history: [InfoHistory] = []
        for revision in temporal.clockRevisions.filter({ $0.photoID == photo.id }).reversed() {
            history.append(InfoHistory(kind: "clock", text: String(localized: "시간 · \(String(describing: PhotoInfoText.clockReason(revision.reason)))"),
                detail: nil, when: revision.createdAt.formatted(date: .abbreviated, time: .shortened), revisionID: revision.id,
                restore: String(localized: "이 시간으로 되돌리기")))
        }
        for revision in temporal.locationRevisions.filter({ $0.photoID == photo.id }).reversed() {
            let name = revision.manualAnchor.map { $0.placeName.isEmpty ? String(localized: "지도에서 고른 위치") : $0.placeName }
                ?? (revision.estimate == nil ? String(localized: "사진에 기록된 위치") : String(localized: "추정한 위치"))
            history.append(InfoHistory(kind: "location", text: String(localized: "위치 · \(String(describing: name))"),
                detail: revision.reason.isEmpty ? nil : PhotoInfoText.placeReason(revision.reason),
                when: revision.createdAt.formatted(date: .abbreviated, time: .shortened), revisionID: revision.id,
                restore: revision.manualAnchor == nil ? nil : String(localized: "이 위치로 되돌리기")))
        }
        let thumb = session?.url.appendingPathComponent("Thumbnails/\(photo.id.uuidString).jpg", isDirectory: false)
        let tripID = snapshot.trips.trips.first { $0.trip.photoIDs.contains(photo.id) }?.trip.id
        var received: ReceivedEstimateInfo?
        if let tripID, let record = try? await openSession().sharedPhotoEstimates(tripID: tripID)[photo.id],
           record.estimate != nil || record.ownerDecision == .rejected {
            received = ReceivedEstimateInfo(explanation: record.explanation, decision: record.ownerDecision?.rawValue,
                                            confidence: record.ownerDecision == nil ? record.estimate.map { Int(($0.confidence * 100).rounded()) } : nil)
        }
        return PhotoInfoResult(photoID: photo.id, filename: photo.filename.composed,
            thumbPath: thumb.flatMap { FileManager.default.fileExists(atPath: $0.path) ? Self.nativePath($0.path) : nil },
            captureLine: captureLine, place: place, placeBasis: placeBasis,
            cameraLine: [photo.metadata.camera ?? String(localized: "카메라 정보 없음"), photo.metadata.lens].compactMap { $0 }.joined(separator: " · "),
            latitude: position.coordinate?.latitude, longitude: position.coordinate?.longitude,
            notices: notices, canPlaceOnMap: tripID != nil, tripID: tripID, originalMissing: missing, path: Self.nativePath(path),
            details: details, related: relatedGroups, previewIssue: issue, history: history,
            received: received)
    }

    // MARK: Trip editor

    /// A new library at `path` (made as the Mac app's 새 보관함 makes one), opened.
    private func createLibrary(_ input: CreateLibraryParams) async throws -> LibraryResult {
        let url = URL(fileURLWithPath: input.path, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw ServiceError(kind: "exists", message: "Something is already at \(input.path).")
        }
        closeLibrary()
        let title = input.title ?? url.deletingPathExtension().lastPathComponent
        _ = try LibrarySession.create(at: url, title: title)
        return try await openLibrary(OpenLibraryParams(path: url.path, deferCheck: nil))
    }

    /// What the trip editor opens with, as the Mac app's 새 여행… and 여행 편집 open it (`TripEditing`).
    private func tripDraft(_ input: TripDraftParams) async throws -> TripDraftResult {
        let (snapshot, _) = try await currentSnapshot(refreshing: true)
        let existing = try input.tripID.map { id in
            guard let found = snapshot.trips.trips.first(where: { $0.trip.id == id }) else { throw ServiceError.notFound("Trip \(id)") }
            return found
        }
        let new = existing == nil
            ? TripEditing.newTrip(photos: snapshot.photos, temporal: snapshot.temporal, trips: snapshot.trips.trips, around: input.aroundPhotoID) : nil
        let zone = TripEditing.zone(saved: existing?.trip.timeZoneID, proposed: new?.proposal?.timeZoneID)
        // The dates are read in the zones of the first and last days once the trip is open here, as on the Mac.
        let open = existing.flatMap { opened[$0.trip.id] }
        let zones = existing.flatMap { trip in open.map { TripHeaderText.periodZones(trip.trip, days: $0.days) } }
        let start = existing?.trip.start ?? new?.start ?? Date(), end = existing?.trip.end ?? new?.end ?? Date()
        let proposal = existing == nil ? new?.proposal : nil
        return TripDraftResult(existingTripID: existing?.trip.id, heading: existing == nil ? String(localized: "새 여행") : String(localized: "여행 편집"),
            saveTitle: existing == nil ? String(localized: "만들기") : String(localized: "저장"),
            title: existing?.trip.title ?? "", start: start, end: end, zone: zone,
            startZone: zones?.start ?? zone, endZone: zones?.end ?? zone, localDays: zones != nil,
            startDate: Self.civilDate(start, zone: zones?.start ?? zone), endDate: Self.civilDate(end, zone: zones?.end ?? zone),
            periodKnown: existing != nil || (new?.periodKnown ?? false),
            periodNote: TripEditing.periodNote(proposal: proposal, asProposed: true, localDays: zones != nil),
            photoIDs: existing?.trip.photoIDs ?? new?.photoIDs ?? [],
            sourceIDs: existing?.trip.evidenceSourceIDs ?? new?.sourceIDs ?? [],
            unusedModes: existing == nil ? [] : open.map { $0.workspace.unusedModes.map(\.rawValue).sorted() },
            modeChoices: TripTravelFacts.choices.map { ModeChoice(mode: $0.rawValue, title: RecallUnknownHopText.choiceTitle($0)) },
            evidenceSources: snapshot.temporal.sources.map { EvidenceChoice(id: $0.id, title: TripEditing.evidenceTitle($0.title), pointCount: $0.pointCount) })
    }

    /// The photos the editor's dates take in, and what stays chosen (`TripEditorPhotoSelection`), with the line
    /// under the dates. The screen keeps `included`, `excluded` and `followsPeriod` between calls and sends them back.
    private func periodPhotos(_ input: PeriodPhotosParams) async throws -> PeriodPhotosResult {
        let (snapshot, display) = try await currentSnapshot(refreshing: false)
        let existing = input.tripID.flatMap { id in snapshot.trips.trips.first { $0.trip.id == id } }
        let saved = Set(existing?.trip.photoIDs ?? input.saved ?? [])
        let key = "\(existing?.id.uuidString ?? "new"):\(snapshot.photos.count):\(saved.count):\(input.zone ?? "")"
        let catalog: TripPhotoPeriodCatalog
        if let kept = editorCatalog, kept.key == key { catalog = kept.catalog } else {
            let zones = [input.zone.flatMap(TimeZone.init(identifier:)), .current].compactMap { $0 }
            catalog = TripPhotoPeriodCatalog.make(photos: snapshot.photos, temporal: snapshot.temporal, trips: try await openSession().tripRevisionHistory(),
                                                  tripID: existing?.trip.id, members: saved, zones: zones)
            editorCatalog = (key, catalog)
        }
        var selection = TripEditorPhotoSelection(saved: saved, included: Set(input.included ?? []), excluded: Set(input.excluded ?? []),
                                                 followsPeriod: input.followsPeriod ?? true)
        // As TripEditorView.applyPeriod: the whole days picked, the first date where the trip began, the last where it ended.
        var delta: TripPhotoPeriodDelta?
        if let startDay = input.start, let endDay = input.end {
            let startZone = TimeZone(identifier: input.startZone ?? "") ?? .gmt, endZone = TimeZone(identifier: input.endZone ?? "") ?? .gmt
            guard let first = Self.midnight(startDay, zone: startZone), let last = Self.midnight(endDay, zone: endZone) else {
                throw ServiceError.invalidParams("start and end are dates like 2025-11-02.")
            }
            let savedPeriod = existing.map { ($0.trip.start, $0.trip.end) } ?? (input.draftStart ?? .distantPast, input.draftEnd ?? .distantPast)
            let period = TripPeriodDays.period(start: first, end: last, startZone: startZone, endZone: endZone, saved: savedPeriod)
            let previous = existing.map { DateInterval(start: $0.trip.start, end: max($0.trip.start, $0.trip.end)) }
            if last >= first { delta = catalog.delta(members: saved, previous: previous, start: period.start, end: period.end) }
        }
        if input.datesChanged == true { selection.periodChanged(delta) } else { selection.read(delta) }
        let shownBefore = Set(snapshot.photos.lazy.filter { selection.shows($0.id) }.map(\.id))
        if input.revert == true { selection.revert() }
        if input.clear == true { selection.clear(shownBefore) }
        if let toggle = input.toggle { selection.toggle(toggle) }
        let shown = snapshot.photos.filter { selection.shows($0.id) }
        let library = session?.url
        let stored = await storedThumbnail()
        return PeriodPhotosResult(summary: selection.summary, chosenCount: selection.photoIDs.count, isChanged: selection.isChanged,
            chosen: Array(selection.photoIDs), included: Array(selection.included), excluded: Array(selection.excluded),
            followsPeriod: selection.followsPeriod,
            photos: shown.map { photo in
                let value = display.value(for: photo.id)
                let thumb = library?.appendingPathComponent("Thumbnails/\(photo.id.uuidString).jpg", isDirectory: false)
                return BrowsedPhoto(photoID: photo.id, filename: photo.filename.composed, relativePath: photo.relativePath,
                    localTimestamp: value?.localTimestamp, timeBasis: Self.basis(value?.basis), timeNote: PhotoBrowsing.timeNote(value?.basis),
                    thumbPath: thumb.flatMap { stored($0) ? Self.nativePath($0.path) : nil },
                    missing: snapshot.unavailablePhotoIDs.contains(photo.id), changed: snapshot.changedPhotoIDs.contains(photo.id),
                    companionCount: snapshot.relationships.companionIDs(for: photo.id).count,
                    duplicateCount: snapshot.relationships.duplicateCount(for: photo.id),
                    duplicateNote: PhotoBrowsing.duplicateNote(snapshot.relationships.duplicateCount(for: photo.id)), tripID: nil)
            })
    }

    /// Saves the editor's trip as the Mac app does (`TripEditing.save`), refusing what its save button refuses.
    private func saveTrip(_ input: SaveTripParams) async throws -> TripSummary {
        let session = try openSession()
        // The saved trip is looked up in the snapshot already held: every edit refreshes it, and the one after the save
        // below makes the new one. A second full snapshot here cost 2 s of the 4 s on 20,000 photos.
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        let current = try input.tripID.map { id in
            guard let found = snapshot.trips.trips.first(where: { $0.trip.id == id }) else { throw ServiceError.notFound("Trip \(id)") }
            return found
        }
        let zone = TripEditing.zone(saved: current?.trip.timeZoneID, proposed: input.zone)
        let startZone = TimeZone(identifier: input.startZone ?? zone) ?? .gmt, endZone = TimeZone(identifier: input.endZone ?? zone) ?? .gmt
        guard let first = Self.midnight(input.start, zone: startZone), let last = Self.midnight(input.end, zone: endZone) else {
            throw ServiceError.invalidParams("start and end are dates like 2025-11-02.")
        }
        if let blocker = TripEditing.saveBlocker(title: input.title, periodEntered: true, start: first, end: last) {
            throw ServiceError(kind: "invalidTrip", message: blocker)
        }
        let period = TripPeriodDays.period(start: first, end: last, startZone: startZone, endZone: endZone,
                                           saved: current.map { ($0.trip.start, $0.trip.end) }
                                               ?? (input.draftStart ?? .distantPast, input.draftEnd ?? .distantPast))
        let unused = input.unusedModes.map { Set($0.compactMap(TravelMode.init(rawValue:))) }
        let revision = try await TripEditing.save(session: session, current: current, title: input.title, start: period.start, end: period.end,
                                                  zone: zone, photoIDs: Set(input.photoIDs), sourceIDs: Set(input.sourceIDs), unusedModes: unused)
        opened[revision.trip.id] = nil; editorCatalog = nil
        _ = try await currentSnapshot(refreshing: true)
        let trip = revision.trip
        return TripSummary(id: trip.id, title: trip.title.composed, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
                           photoCount: trip.photoIDs.count, line: TripHeaderText.listLine(trip))
    }

    private func deleteTrip(_ tripID: UUID) async throws -> DeletedTripResult {
        let session = try openSession()
        let (snapshot, _) = try await currentSnapshot(refreshing: true)
        guard let trip = snapshot.trips.trips.first(where: { $0.trip.id == tripID })?.trip else { throw ServiceError.notFound("Trip \(tripID)") }
        try await session.deleteTrip(tripID: tripID)
        opened[tripID] = nil; editorCatalog = nil
        _ = try await currentSnapshot(refreshing: true)
        return DeletedTripResult(deleted: true, status: TripEditing.deletedLine(trip.title))
    }

    /// A path as this system writes it: backslashes on Windows, where Foundation's paths use forward slashes.
    static func nativePath(_ path: String) -> String {
        #if os(Windows)
        return path.replacingOccurrences(of: "/", with: "\\")
        #else
        return path
        #endif
    }

    /// Midnight of a civil date ("2025-11-02") in `zone`.
    private static func midnight(_ day: String, zone: TimeZone) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// The civil date of `date` in a zone, "2025-11-02".
    private static func civilDate(_ date: Date, zone: String) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func openSession() throws -> LibrarySession {
        guard let session else { throw ServiceError.noLibrary }
        return session
    }

    private func tripSummaries(refreshing: Bool) async throws -> [TripSummary] {
        let session = try openSession()
        if refreshing || snapshot == nil { snapshot = try await session.snapshot() }
        guard let snapshot else { throw ServiceError.noLibrary }
        return snapshot.trips.trips.map {
            TripSummary(id: $0.trip.id, title: $0.trip.title.composed, start: $0.trip.start, end: $0.trip.end,
                        timeZoneID: $0.trip.timeZoneID, photoCount: $0.trip.photoIDs.count, line: TripHeaderText.listLine($0.trip))
        }
    }

    // MARK: Trip

    func loadTrip(_ tripID: UUID, reloading: Bool, quick: Bool = false, again: Bool = false) async throws -> OpenTrip {
        if !reloading, let trip = try await loadUnderWay(tripID) { return trip }
        let session = try openSession()
        guard try await tripSummaries(refreshing: false).contains(where: { $0.id == tripID }) else { throw ServiceError.notFound("The trip \(tripID)") }
        // Another call may have begun, or ended, the same read meanwhile.
        if !reloading, let trip = try await loadUnderWay(tripID) { return trip }
        guard let snapshot else { throw ServiceError.noLibrary }
        let left = passedOver(tripID)
        if left, quick || Self.isScreenRead { throw CancellationError() }
        // Work on a trip the window has left (an edit still finishing) must not take the place of the trip on screen.
        if !left { refineTask?.cancel(); refineTask = nil }
        loadCount += 1
        let count = loadCount, dropsBefore = drops
        guard quick else {
            let timeZones = self.timeZones, airports = self.airports
            let load = FullLoad(id: count, drops: dropsBefore, task: Task.detached(priority: Task.currentPriority) {
                try await OpenTrip.load(tripID: tripID, session: session, snapshot: snapshot, timeZones: timeZones, airports: airports)
            })
            fullLoads[tripID] = load
            defer { if fullLoads[tripID]?.id == count { fullLoads[tripID] = nil }; settleLines(tripID) }
            let trip = try await value(of: load, tripID)
            if drops == dropsBefore, !passedOver(tripID), opened[tripID] == nil || count > openedLoad {
                keep(trip, tripID, load: count)
            }
            return trip
        }
        let timeZones = self.timeZones, airports = self.airports
        let load = Task.detached(priority: .userInitiated) {
            try await OpenTrip.load(tripID: tripID, session: session, snapshot: snapshot, timeZones: timeZones, airports: airports, deferLines: true)
        }
        let number = Self.requestNumber
        if let number, quickOpens[number / 1_000_000_000]?.number == number { quickOpens[number / 1_000_000_000]?.load = load }
        // The held integrity check waits for this as for a second pass.
        refinesRunning += 1
        defer { refinesRunning -= 1 }
        var trip = try await load.value
        // Another trip was opened while this one was finishing: it must not take its place.
        if load.isCancelled || passedOver(tripID) { throw CancellationError() }
        if let number, quickOpens[number / 1_000_000_000]?.number == number { quickOpens[number / 1_000_000_000]?.load = nil }
        // Changed while it was read: read once more, so that what is kept is not the trip as it was.
        if drops != dropsBefore, !again { return try await loadTrip(tripID, reloading: reloading, quick: true, again: true) }
        // A whole read begun after this one is in already, its lines too.
        if count < openedLoad, let whole = opened[tripID], whole.refineToken == nil { announceLines(tripID); return whole }
        let token = UUID()
        trip.refineToken = token
        refineTask?.cancel()
        refineTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.refineTrip(tripID, token: token, snapshot: snapshot, session: session, timeZones: timeZones, airports: airports)
        }
        keep(trip, tripID, load: count)
        linesOwed = tripID
        return trip
    }

    /// The open trip, or the read of it that is under way and still stands for the library as it is.
    private func loadUnderWay(_ tripID: UUID) async throws -> OpenTrip? {
        if let trip = opened[tripID] { return trip }
        // The trip is being opened: its own load answers, a second one beside it would take its place without its lines.
        if let load = quickOpens.values.first(where: { $0.tripID == tripID && $0.load != nil })?.load, let trip = try? await load.value {
            return opened[tripID] ?? trip
        }
        if let load = fullLoads[tripID], load.drops == drops, !load.task.isCancelled { return try await value(of: load, tripID) }
        return nil
    }
    /// Says that a quickly opened trip's lines can be read once nothing that would say so is left running: the second pass
    /// may have been stopped by a whole read, or the open trip dropped under it by an edit or a job. What the screen
    /// reads next then reads the trip whole.
    private func settleLines(_ tripID: UUID) {
        guard linesOwed == tripID, fullLoads[tripID] == nil,
              !quickOpens.values.contains(where: { $0.tripID == tripID && $0.load != nil }) else { return }
        if passedOver(tripID) { linesOwed = nil } else { announceLines(tripID) }
    }
    private func announceLines(_ tripID: UUID) {
        if linesOwed == tripID { linesOwed = nil }
        struct Ready: Encodable { var tripID: UUID }
        if let data = try? RPC.encoder.encode(RPC.Notification(method: "trip.linesReady", params: Ready(tripID: tripID))) { notify(data) }
    }

    /// The second pass of a quick open: draws the lines and stands the estimates, then swaps the trip in unless something
    /// changed it meanwhile (every edit drops the open trip), and says so with `trip.linesReady`.
    func refineTrip(_ tripID: UUID, token: UUID, snapshot: LibrarySnapshot, session: LibrarySession,
                    timeZones: WorldTimeZoneIndex?, airports: AirportCatalog?) async {
        refinesRunning += 1
        defer {
            refinesRunning -= 1
            if refinesRunning == 0, checkRelease {
                Task.detached(priority: .utility) { [weak self] in
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if await self?.refinesRunning ?? 0 == 0 { await session.releaseCheck() }
                }
            }
        }
        let loaded = try? await OpenTrip.load(tripID: tripID, session: session, snapshot: snapshot, timeZones: timeZones, airports: airports)
        // A later quick open's own second pass is under way when the open trip carries another token.
        if let other = opened[tripID]?.refineToken, other != token { return }
        // Stopped by the next load: what it drew may be cut short, so it is not kept.
        guard let full = loaded, !Task.isCancelled, opened[tripID]?.refineToken == token else { settleLines(tripID); return }
        var done = full
        done.journalDays = opened[tripID]?.journalDays ?? full.journalDays
        keep(done, tripID, load: openedLoad)
        announceLines(tripID)
    }

    private func openTrip(_ tripID: UUID, reloading: Bool, quick: Bool = false) async throws -> TripResult {
        var trip = try await loadTrip(tripID, reloading: reloading, quick: quick)
        // A day's ruled-out modes kept on a span other than its own now move onto it (`ArchiveStore.alignDayUnusedModes`).
        if !trip.workspace.isHistorical, !trip.days.isEmpty, trip.workspace.dayUnusedModesDrift(from: trip.days),
           (try? await openSession().alignDayUnusedModes(tripID: tripID, days: trip.days)) != nil {
            trip = try await loadTrip(tripID, reloading: true)
        }
        let workspace = trip.presentation.workspace
        // Photos by day from the trip's counts, as the Mac app's day strip has them.
        let counts = Dictionary(trip.statistics.days.map { ($0.id, $0.photoCount) }, uniquingKeysWith: { first, _ in first })
        let zones = TripHeaderText.periodZones(workspace.revision.trip, days: trip.days)
        let writing = TripStatistics.writing(days: trip.days, photoCounts: counts, writtenDayIDs: trip.journalDays)
        let fallback = workspace.revision.trip.timeZoneID
        let located = trip.shownCoordinates()
        let lines = trip.presentation.map.map.layers.flatMap(\.geometry)
        return TripResult(
            tripID: tripID, title: workspace.revision.trip.title.composed, timeZoneID: fallback,
            hasAnalysis: workspace.analysis != nil, analysisIsStale: workspace.isAnalysisStale,
            bounds: MapFeatures.bounds(located + lines),
            days: trip.days.map { day in
                let heading = trip.heading(day: day)
                return DaySummary(id: day.id, number: day.number, date: day.displayDate, timeZoneID: day.timeZoneID(fallback: fallback),
                           start: day.interval.start, end: day.interval.end, photoCount: counts[day.id] ?? 0,
                           color: DayColors(day: day.number), journal: trip.journalDays.contains(day.id),
                           title: String(localized: "\(day.number)일차"), dateText: heading.date,
                           town: heading.town, summary: heading.summary)
            },
            severalDaysColor: .severalDays,
            subtitle: TripHeaderText.subtitle(workspace.revision.trip, zones: zones, statistics: trip.statistics,
                                              routeCurrent: workspace.analysis != nil && !workspace.isAnalysisStale),
            line: TripHeaderText.listLine(workspace.revision.trip, zones: zones),
            writtenDays: writing.written, writableDays: writing.of,
            warnings: trip.warnings,
            tray: workspace.photos.filter { trip.tray.contains($0.photoID) }
                .sorted { ($0.time ?? .distantFuture, $0.photoID.uuidString) < ($1.time ?? .distantFuture, $1.photoID.uuidString) }.map(\.photoID))
    }

    func day(_ id: String, of trip: OpenTrip) throws -> TripRecallDay {
        guard let day = trip.days.first(where: { $0.id == id }) else { throw ServiceError.notFound("The day \(id)") }
        return day
    }

    private func map(tripID: UUID, day dayID: String?, photos: Bool) async throws -> JSONValue {
        let trip = try await loadTrip(tripID, reloading: false)
        let day = try dayID.map { try self.day($0, of: trip) }
        let drawn = { trip.map(day: day, photos: photos) }
        let work = UncheckedWork(drawn)
        return Self.parallelReads ? await Task.detached(priority: .userInitiated) { work.run() }.value : drawn()
    }

    /// The names in the library's Thumbnails folder, read again only when the folder changed: a call per photo to ask the
    /// file system (0.19 ms each on Windows) cost 120 ms for a 600-photo day. A name missing here is still asked for once.
    /// Read off this actor: tens of thousands of names on a slow drive must not hold up the other calls.
    func thumbnailNames(of library: URL) async -> Set<String> {
        let folder = library.appendingPathComponent("Thumbnails", isDirectory: true).path
        let cached = thumbnailListing
        let earlier = thumbnailRead
        let read = Task.detached(priority: .userInitiated) { () -> (folder: String, changed: Date?, names: Set<String>) in
            // One listing at a time: a call that comes meanwhile takes what the one before it read, unless the folder changed since.
            let before = await earlier?.value
            let changed = (try? FileManager.default.attributesOfItem(atPath: folder))?[.modificationDate] as? Date
            if let before, before.folder == folder, let changed, before.changed == changed { return before }
            if let cached, cached.folder == folder, let changed, cached.changed == changed { return (folder, changed, cached.names) }
            return (folder, changed, Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []))
        }
        thumbnailRead = read
        let found = await read.value
        thumbnailListing = found.changed.map { (folder, $0, found.names) }
        if thumbnailRead == read { thumbnailRead = nil }
        return found.names
    }

    /// Whether a photo's thumbnail file is there, for lists of many photos: by the folder's names, and by the disk only while the listing may lag.
    func storedThumbnail() async -> (URL) -> Bool {
        guard let library = session?.url else { return { _ in false } }
        let names = await thumbnailNames(of: library), settled = thumbnailListingIsSettled()
        return { names.contains($0.lastPathComponent) || (!settled && FileManager.default.fileExists(atPath: $0.path)) }
    }

    /// True when the Thumbnails folder was last changed more than 5 s before it was listed, so a name missing from the listing is a
    /// thumbnail that does not exist and need not be asked of the file system one by one (a folder changed a moment ago can lag
    /// on a coarse clock, as exFAT's 2 s, so names missing from it are still asked for).
    func thumbnailListingIsSettled() -> Bool {
        guard let listing = thumbnailListing else { return false }
        return Date().timeIntervalSince(listing.changed) > 5
    }

    private func dayPhotos(tripID: UUID, day dayID: String) async throws -> DayPhotosResult {
        let trip = try await loadTrip(tripID, reloading: false)
        let day = try self.day(dayID, of: trip)
        let session = try openSession()
        var phases = PhaseTrace("day.photos")
        let records = (snapshot?.photosByID ?? [:])
        phases.step("records")
        let fallback = trip.presentation.workspace.revision.trip.timeZoneID
        let thumbNames = await thumbnailNames(of: session.url)
        let thumbsSettled = thumbnailListingIsSettled()
        func value(_ photo: TripPhotoMoment) -> DayPhoto {
            let thumb = session.url.appendingPathComponent("Thumbnails/\(photo.photoID.uuidString).jpg", isDirectory: false)
            let local = photo.time.map { Self.clock($0, zone: day.timeZoneID(at: $0, fallback: fallback)) }
            let coordinate = trip.shownCoordinate(of: photo)
            return DayPhoto(photoID: photo.photoID, placedElsewhere: trip.dayPlacements[photo.photoID] != nil, filename: records[photo.photoID]?.filename.composed, time: photo.time, localTime: local,
                            latitude: coordinate?.latitude, longitude: coordinate?.longitude,
                            locationBasis: photo.locationBasis.rawValue, placement: trip.placement(of: photo),
                            thumbPath: (thumbNames.contains(photo.photoID.uuidString + ".jpg") || (!thumbsSettled && FileManager.default.fileExists(atPath: thumb.path))) ? thumb.path : nil,
                            held: trip.tray.contains(photo.photoID), hidden: trip.choices[photo.photoID] == .hidden,
                            roughPosition: trip.leavesOutRoughPosition(photo, error: records[photo.photoID]?.metadata.horizontalPositioningErrorMeters),
                            offRoute: nil)
        }
        /// The off-route lines of a photo the route leaves out (`ArchiveStore.offRouteSuggestion`, `RecallPhotoPlacementRow`).
        func withHint(_ shown: DayPhoto, _ photo: TripPhotoMoment) -> DayPhoto {
            guard shown.placement == "unreachable" || shown.roughPosition, let time = photo.time, let coordinate = photo.coordinate else { return shown }
            let witnesses = trip.witnessCache.witnesses { Self.offRouteWitnesses(trip: trip, records: records) }
            let made = OffRoutePhotoSuggestion.suggest(for: .init(time: time, coordinate: coordinate),
                                                      among: witnesses.compactMap { $0.id == photo.photoID ? nil : $0.fix })
            var shown = shown
            let rules = trip.readingRules
            shown.offRoute = OffRouteHint(
                place: made.place.map { .init(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, time: $0.time,
                                              areaName: rules.areaName(at: $0.coordinate)) },
                visit: made.visit.map { visit in
                    let zone = day.timeZoneID(at: visit.time, fallback: fallback)
                    return .init(time: visit.time, when: Self.dayAndTime(visit.time, zoneID: zone), timeZoneID: zone)
                })
            return shown
        }
        // The photos taken that day less those the owner put in another day, plus those put in this one (`PhotoDayPlacements`).
        let moments = RecallDayEvents.dayPhotos(trip.presentation.workspace.photos, day: day, placements: trip.dayPlacements)
            .sorted { ($0.time ?? .distantPast, $0.photoID.uuidString) < ($1.time ?? .distantPast, $1.photoID.uuidString) }
        let build = { moments.map { withHint(value($0), $0) } }
        // TRAILBACKD_PARALLEL_READS=1: the work reads only values copied above, so it runs beside other calls instead of in line with them.
        let work = UncheckedWork(build)
        let photos = Self.parallelReads ? await Task.detached(priority: .userInitiated) { work.run() }.value : build()
        phases.step("photos \(photos.count)")
        let untimed = trip.days.last?.id == day.id
            ? trip.presentation.workspace.photos.filter { $0.time == nil && trip.choices[$0.id] != .hidden }.map(value) : []
        return DayPhotosResult(tripID: tripID, day: day.id, photos: photos, untimed: untimed)
    }

    /// The photos that can say where the traveller was, as `ArchiveStore.offRouteWitnesses` takes them: the positions the map draws.
    static func offRouteWitnesses(trip: OpenTrip, records: [UUID: PhotoRecord]) -> [(id: UUID, fix: OffRoutePhotoSuggestion.Fix)] {
        let photos = trip.presentation.workspace.photos
        let kept = Set(trip.choices.filter { [.recorded, .confirmed].contains($0.value) }.keys)
        let excluded = trip.placements.impossible.union(trip.tray)
        let recorded = photos.compactMap { photo -> PhotoFixFusion.Fix? in
            guard photo.locationBasis == .embedded, !trip.tray.contains(photo.id), let time = photo.time, let coordinate = photo.coordinate else { return nil }
            let metadata = records[photo.id]?.metadata
            return .init(id: photo.id, time: time, coordinate: coordinate, camera: metadata?.camera ?? "",
                         accuracyMeters: metadata?.horizontalPositioningErrorMeters)
        }
        let located = photos.compactMap { photo -> (id: UUID, fix: OffRoutePhotoSuggestion.Fix)? in
            guard let time = photo.time, let coordinate = photo.coordinate else { return nil }
            return (photo.id, .init(time: time, coordinate: coordinate))
        }
        return OffRoutePhotoSuggestion.witnesses(recorded: recorded, located: located, estimates: trip.placements.estimates, kept: kept, excluded: excluded)
    }

    /// "M월 d일 HH:mm" in a zone (`RecallPhotoPlacementRow.dayAndTime`).
    static func dayAndTime(_ date: Date, zoneID: String) -> String {
        let formatter = ZoneFormatter(); formatter.locale = AppLanguage.locale
        formatter.timeZone = TimeZone(identifier: zoneID); formatter.dateFormat = AppLanguage.isEnglish ? "MMM d HH:mm" : "M월 d일 HH:mm"
        return formatter.string(from: date)
    }

    /// A day's itinerary entries as the Mac app makes them (`RecallDayEvents`): its time zone changes and its
    /// photo groups in day order. The rows, moves and blocks built from them come next.
    /// The same day asked for again while it is being read (the screen asks twice on opening) waits for that read when nothing changed since it began.
    private func sharedDayItinerary(tripID: UUID, day dayID: String) async throws -> DayItineraryResult {
        guard let session, let token = try? await session.changeToken() else { return try await dayItinerary(tripID: tripID, day: dayID) }
        let key = "\(tripID.uuidString)|\(dayID)|\(openedGeneration)|\(token)"
        if let running = itineraryFlights[key] { return try await running.value }
        let work = Task { try await self.dayItinerary(tripID: tripID, day: dayID) }
        itineraryFlights[key] = work
        defer { itineraryFlights[key] = nil }
        return try await work.value
    }

    private func dayItinerary(tripID: UUID, day dayID: String) async throws -> DayItineraryResult {
        let trip = try await loadTrip(tripID, reloading: false)
        let day = try self.day(dayID, of: trip)
        let fallback = trip.presentation.workspace.revision.trip.timeZoneID
        var phases = PhaseTrace("day.itinerary")
        let made = trip.events(day: day)
        phases.step("events")
        // The day's record: the owner's blocks cut the day's groups into runs, and their memos stand between
        // the rows (RecallDayTimelineView.automaticTimeline).
        let session = try openSession()
        let journals = try await session.journalSnapshot(ofTrip: tripID)
        phases.step("journal snapshot")
        let record = journals.days.first { $0.tripID == tripID && $0.day == day.id }
        let revision = record.flatMap { journals.revision(for: $0.id) }
        let cells = revision?.cells ?? []
        let runs = RecallDayRuns.make(events: made.items, times: trip.workspace.isHistorical ? [:] : trip.runTimes(day: day), cells: cells)
        // The day's rows, one per entry, with the place headings the Mac app's itinerary gives them (RecallReadingRows).
        phases.step("journal+runs")
        let rules = trip.readingRules
        let materials = Dictionary(((try await currentSnapshot(refreshing: false)).0.temporal.sources).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let rows = rules.rows(RecallDayRuns.events(made.items, runs: runs))
        let layout = JournalItineraryLayout(cells: cells, shownPhotoIDs: Set(runs.day.photoIDs))
        let notes = layout.placements(rowOf: RecallDayRuns.rowOfPhoto(rows))
        let byID = Dictionary(cells.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func noteItems(_ cells: [JournalCell]) -> [DayItem] {
            cells.map { cell in
                let run = layout.run(of: cell.id)
                return .note(NoteEntry(id: cell.id, cellKind: cell.kind.rawValue, title: cell.displayTitle, text: cell.text,
                                       index: run?.index ?? 0, count: run?.count ?? 1))
            }
        }
        let stopRecords = TripPlaceStop.current(try await openSession().tripPlaceStopRevisions(tripID: tripID))
            .filter { day.interval.contains($0.time) }
        let activeJoins = trip.workspace.isHistorical ? [] : ((try? await openSession().activeRecallMoveJoins(tripID: tripID)) ?? [])
        let stopSlots = Dictionary(grouping: stopRecords) { stop in rows.firstIndex { stop.time <= $0.start } ?? rows.count }
        phases.step("rows")
        let placed = trip.hops(rows: rows, day: day)
        phases.step("hops")
        let grouping = trip.dayGrouping(GroupingInput(rows: rows, placed: placed, day: day, stops: stopSlots, joins: activeJoins))
        phases.step("grouping")
        var entries = rows.map { row -> ItineraryEntry in
            var entry = Self.entry(row.events[0], day: day, fallback: fallback)
            entry.heading = row.placeHeading; entry.headingOriginal = row.placeOriginal
            entry.headingIsAirport = row.placeHeading == nil ? nil : row.airport != nil
            entry.place = row.placeID; entry.name = rules.placeTitle(row)
            let event = row.events[0]
            if let owner = event.owner, let cell = byID[owner] {
                entry.block = BlockInfo(cellID: owner, title: cell.displayTitle, text: cell.text)
            }
            switch event.content {
            case .timeZone(let change):
                let words = RecallWords.timeZoneChange(change)
                entry.title = words.title; entry.detail = words.detail
            case .photos(let photos, let episode):
                // As the Mac app's group line reads outside a block (RecallDayTimelineView.photoGallery).
                let shows = day.contains(event.start)
                let zone = day.timeZoneID(at: event.start, fallback: fallback)
                let title = RecallWords.groupTitle(photos, episode: episode, inMove: false,
                    placeHeadingAbove: event.placeChapter != nil || rules.areaChapter(event) != nil, showsTimeRange: shows, zoneID: zone,
                    home: fallback) {
                    RecallWords.namedByArea(episode) ? rules.areaName(at: photos.lazy.compactMap { RecallDayEvents.shownCoordinate(of: $0, estimates: trip.placements.estimates) }.first) : nil
                }
                entry.title = title
                entry.detail = RecallWords.groupDetail(photos, episode: episode, title: title, showsTimeRange: shows)
                if let context = episode?.context {
                    let source: String = context.basis == .stationVicinity ? String(localized: "시간표의 역 위치")
                        : context.basis == .landmarkVisit ? String(localized: "사진 위치와 머문 시간")
                        : context.basis.isWaterRoute ? String(localized: "공개 항로 후보")
                        : context.basis.isReviewed ? String(localized: "사용자 검토") : String(localized: "Google Timeline 해석")
                    let note = context.reviewReason?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let words = Self.visitContext(context, hasMissingGPS: photos.contains { $0.coordinate == nil }, days: [day], fallbackZone: fallback, materials: materials)
                    entry.evidence = ContextEvidence(source: source, basis: String(describing: context.basis), start: context.start, end: context.end,
                        mode: context.basis.isMovement && context.mode != .unknown ? context.mode.rawValue : nil,
                        reviewNote: (note?.isEmpty ?? true) ? nil : note,
                        sourcePath: context.basis.isWaterRoute || context.basis == .stationVicinity ? context.sourcePath : nil,
                        missingGPS: photos.contains { $0.coordinate == nil }, sourceID: context.sourceID,
                        headline: words.headline, details: words.details)
                }
            }
            return entry
        }
        for index in entries.indices {
            entries[index].unheaded = grouping.layout.unheaded.contains(index) ? true : nil
            entries[index].reheadedFrom = grouping.layout.reheaded[index].map { rows[$0].id }
        }
        phases.step("entries")
        // The moves between the groups, each before the row it leads to, and the day's last after every row.
        var items: [DayItem] = []
        var hopsByKey: [String: RecallHop] = [:]
        for run in placed.before.values + (placed.after.map { [$0] } ?? []) { for item in run.placed { hopsByKey[item.hop.rowKey] = item.hop } }
        func hopEntries(_ run: RecallHopPlacement.Run<RecallHop>?, to: Int?) -> [DayItem] {
            run?.placed.map { placed in
                var entry = Self.entry(placed.hop, from: placed.from.map { rows[$0].id }, trip: trip, day: day, fallback: fallback)
                entry.hop?.stays = grouping.stays.contains(placed.hop.rowKey) ? true : nil
                entry.hop?.movedBefore = grouping.layout.moved[placed.hop.rowKey].map { rows[$0].id }
                entry.hop?.foldedInto = grouping.layout.folded[placed.hop.rowKey]
                if let run = grouping.runs[placed.hop.rowKey] {
                    entry.hop?.run = RunInfo(kind: run.kind.rawValue, start: run.span.start, end: run.span.end,
                                             takesBefore: run.widensStart, takesAfter: run.widensEnd,
                                             legs: grouping.legs[OpenTrip.runKey(run)] ?? [])
                }
                // A ride's line reads every leg it stands for (RecallHopRow.body, `ride(_:)`): its head carries the legs' reading together.
                let folded = entry.hop?.foldedInto
                var together: [RecallHop] = []
                if let run = grouping.runs[placed.hop.rowKey], run.kind != .flights, folded == nil {
                    together = (grouping.legs[OpenTrip.runKey(run)] ?? []).compactMap { hopsByKey[$0] }.filter { $0.rowKey != placed.hop.rowKey }
                }
                entry.hop?.words(Self.hopWords(placed.hop, from: placed.from.flatMap { rules.placeTitle(rows[$0]) },
                                              to: to.flatMap { rules.placeTitle(rows[$0]) }, trip: trip, day: day, fallback: fallback,
                                              legs: together, span: folded == nil ? grouping.runs[placed.hop.rowKey].flatMap { $0.kind == .flights ? nil : $0.span } : nil))
                return .entry(entry)
            } ?? []
        }
        if entries.isEmpty {
            // A day without photos: its memos, then those after every photo.
            items += noteItems(notes.before.sorted { $0.key < $1.key }.flatMap(\.value) + notes.end)
        } else {
            // In front of each row: its moves, then the memos in the gap before it (RecallDayTimelineView.rowPiece).
            for (index, entry) in entries.enumerated() {
                items += hopEntries(placed.before[index], to: index)
                items += noteItems(notes.before[index] ?? [])
                items.append(.entry(entry))
            }
            items += hopEntries(placed.after, to: nil)
            items += noteItems(notes.end)
        }
        phases.step("hopEntries")
        let journal = record.flatMap { record in revision.map {
            JournalInfo(journalID: record.id, revisionID: $0.id, title: $0.title, narrative: $0.narrative)
        } }
        let zoneID = day.timeZoneID(fallback: trip.workspace.revision.trip.timeZoneID)
        let places = stopRecords.map { stop in
                PlaceStopInfo(id: stop.id, title: stop.title, name: stop.name, time: stop.time,
                              localTime: (stop.timeIsEstimate ? "≈" : "") + Self.clock(stop.time, zone: day.timeZoneID(at: stop.time, fallback: zoneID)),
                              timeIsEstimate: stop.timeIsEstimate, latitude: stop.latitude, longitude: stop.longitude,
                              kind: stop.kind.rawValue, symbol: Self.placeStopSymbol(stop.kind))
            }
        // A day nothing is written on yet asks for its record at the top (`RecallDayTimelineView.invitation`).
        var invitation: String? = nil
        if !trip.workspace.isHistorical, !cells.contains(where: { $0.kind == .note || !$0.text.isEmpty }) {
            let groups = rows.filter { $0.firstPhotoID != nil }
            if let first = groups.first, let last = groups.last {
                invitation = RecallDayInvitation.text(from: rules.placeTitle(first), to: rules.placeTitle(last), photos: groups.reduce(0) { $0 + $1.photoCount })
            }
        }
        return DayItineraryResult(tripID: tripID, day: day.id, entries: items, warning: made.warning, journal: journal,
                                  canWrite: !trip.workspace.isHistorical, invitation: invitation, places: places,
                                  moveJoins: activeJoins
                                    .filter { $0.span.intersects(day.interval) }.map {
                                        MoveJoinInfo(kind: $0.join.kind.rawValue, start: $0.span.start, end: $0.span.end, takesPhotos: $0.join.takesPhotos == true)
                                    },
                                  blocks: Self.blocks(grouping.table, rows: rows, hops: placed))
    }

    /// The blocks the rows make under a place heading or a move (`RecallItineraryBlocks.table`), by the ids of their rows.
    private static func blocks(_ table: RecallItineraryBlocks.Table, rows: [RecallReadingRow],
                               hops: RecallHopPlacement.Result<RecallHop>) -> [GroupBlock] {
        let hopIDs = Dictionary(uniqueKeysWithValues: (hops.before.values.flatMap(\.placed) + (hops.after?.placed ?? [])).map { ($0.hop.rowKey, $0.hop.rowKey) })
        return table.blocks.map { block in
            let head: String
            switch block.head {
            case .place(let row): head = rows[row].id
            case .move(let hop): head = hopIDs[hop] ?? hop
            }
            return GroupBlock(kind: block.kind == .move ? "move" : "place", head: head, firstRow: rows[block.rows.lowerBound].id,
                              lastRow: rows[block.rows.upperBound].id, start: block.start, end: block.end, photos: block.photos)
        }
    }

    /// 지도에서 장소 찾기, as the Mac app's search: the OpenStreetMap place data first (a place store file named
    /// by TRAILBACKD_PLACE_STORE, else the hosted place pack around the view and the trip), then the trip's own
    /// places, ranked by the match, by closeness to the view and the trip, and by renown. Apple Maps, the Mac's
    /// last source, has no stand-in: the place data answers alone. The owner's place pins are not among the
    /// trip's places yet.
    private func searchPlaces(_ input: PlaceSearchParams) async throws -> PlaceSearchResultDTO {
        var trip = RecallMapSearchTrip.empty
        if let tripID = input.tripID {
            let opened = try await loadTrip(tripID, reloading: false)
            let revision = opened.workspace.revision.id
            if let kept = searchTrips[revision] { trip = kept } else {
                let photos = opened.workspace.photos.compactMap { moment -> RecallMapSearchTrip.Photo? in
                    guard let coordinate = opened.shownCoordinate(of: moment), !coordinate.isNullIsland else { return nil }
                    return .init(id: moment.photoID, coordinate: coordinate, time: moment.time)
                }
                trip = RecallMapSearchTrip.make(key: revision.uuidString, photos: photos, visits: opened.landmarks, pins: [], areaNames: opened.areaNames)
                searchTrips[revision] = trip
            }
        }
        let view = input.viewport
        let center = view.flatMap { try? GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
        let span = view.map { max($0.latitudeSpan * 111_320, $0.longitudeSpan * 111_320 * cos($0.latitude * .pi / 180)) }
        let query = PlaceSearchQuery(input.text, context: PlaceSearchContext(viewCenter: center, viewSpanMetres: span, tripPoints: trip.samplePoints))
        guard query.isSearchable else { return PlaceSearchResultDTO(text: input.text, places: [], notes: []) }
        let source = await Self.placeSource(for: query.context)
        let search = PlaceSearch(sources: [source, PlaceSearchListSource(trip.places)])
        let response = try await search.results(for: query)
        let places = response.results.map { result -> FoundPlace in
            let place = result.place
            return FoundPlace(id: place.id, title: place.title, kindLabel: result.kindLabel, kind: place.kind.rawValue,
                matchedName: result.matchedName, detail: place.detail, coordinates: [place.coordinate.longitude, place.coordinate.latitude],
                bounds: place.bounds.map { [$0.west, $0.south, $0.east, $0.north] }, cameraRadiusMetres: place.cameraRadiusMetres,
                nearbyPhotoIDs: trip.nearbyPhotos(place))
        }
        return PlaceSearchResultDTO(text: input.text, places: places, notes: response.notes.map(\.rawValue).sorted())
    }

    /// The place data a search reads: the store file named by TRAILBACKD_PLACE_STORE, else the hosted place
    /// pack, its chunks around the view and the trip fetched first (kept, so the next search nearby asks nothing).
    private static func placeSource(for context: PlaceSearchContext) async -> OfflinePlaceSearchSource {
        if let path = ProcessInfo.processInfo.environment["TRAILBACKD_PLACE_STORE"], !path.isEmpty,
           let store = try? OfflinePlaceStore.open(URL(fileURLWithPath: path)) {
            return OfflinePlaceSearchSource(index: placeIndex, store: { store }, block: { nil })
        }
        guard let pack = HostedPlacePackClient.hosted else { return OfflinePlaceSearchSource(store: { nil }, block: { nil }) }
        let languages = AppLanguage.placePackLanguages
        _ = try? await pack.prepare(boxes: OfflinePlaceSearchSource.nearbyBoxes(context), groups: Set(HostedPlacePack.Group.allCases), languages: languages)
        let store = pack.store(languages: languages)
        return OfflinePlaceSearchSource(store: { store }, block: { nil })
    }
    private static let placeIndex = PlaceSearchIndex()

    /// The photo icons a map shows for a camera, as the Mac app's trip map groups them.
    private func photoGroups(_ input: PhotoGroupsParams) async throws -> PhotoGroupsResult {
        var phases = PhaseTrace("map.photoGroups")
        let trip = try await loadTrip(input.tripID, reloading: false)
        phases.step("loadTrip")
        let day = try input.day.map { try self.day($0, of: trip) }
        let key = "\(input.tripID):\(input.day ?? "all")"
        let kept = mapCameras[key]
        let camera = input.viewport
        guard let projection = RecallMapProjection.make(latitude: camera.latitude, longitude: camera.longitude, latitudeSpan: camera.latitudeSpan,
                                                        longitudeSpan: camera.longitudeSpan, width: camera.width, height: camera.height,
                                                        previous: kept?.projection) else {
            throw ServiceError.invalidParams("The viewport needs a finite center, positive spans and a positive size.")
        }
        // A day's map groups its photos as the day's itinerary bundles them (RecallDayTimelineView.mapBundles).
        var bundles: RecallItineraryBundles?
        if let day, !trip.workspace.isHistorical {
            let journals = try await openSession().journalSnapshot(ofTrip: input.tripID)
            phases.step("journalSnapshot")
            let cells = journals.days.first { $0.tripID == input.tripID && $0.day == day.id }.flatMap { journals.revision(for: $0.id)?.cells } ?? []
            let events = trip.events(day: day).items
            phases.step("events")
            let times = trip.runTimes(day: day)
            phases.step("runTimes")
            let runs = RecallDayRuns.make(events: events, times: times, cells: cells)
            bundles = RecallItineraryBundles(tripRevisionID: trip.workspace.revision.id, day: runs.day, runs: runs.runs, cells: cells)
            phases.step("runs+bundles")
        }
        let made = try trip.photoGroups(day: day, projection: projection, previous: kept?.projection == projection ? kept?.cells ?? .init() : .init(),
                                        bundles: bundles)
        phases.step("trip.photoGroups")
        mapCameras[key] = (projection, made.cells)
        let home = trip.workspace.revision.trip.timeZoneID, library = session?.url
        var changes: [String: (change: String?, canReset: Bool)] = [:]
        var thumbNames: Set<String> = []
        if let library { thumbNames = await thumbnailNames(of: library) }
        let thumbsSettled = thumbnailListingIsSettled()
        let groups = made.groups.map { group -> MapPhotoGroup in
            let bundle = bundles.flatMap { $0.bundle(forGroup: group.id) ?? $0.bundle(forGroup: String(group.id.dropFirst(RecallMapClusterRequest.bundlePrefix.count))) }
            let offer = bundle.map { found -> (change: String?, canReset: Bool) in
                if let known = changes[found.id] { return known }
                let made = trip.bundleChange(found); changes[found.id] = made; return made
            }
            let first = group.photos.first
            let shownDay = first?.time.flatMap { time in trip.days.first { $0.contains(time) } } ?? day
            let time = first?.time.map { RecallWords.time($0, zoneID: (shownDay ?? day)?.timeZoneID(at: $0, fallback: home) ?? home) }
            let thumb = first.flatMap { library?.appendingPathComponent("Thumbnails/\($0.id.uuidString).jpg", isDirectory: false) }
            return MapPhotoGroup(id: group.id, coordinates: [group.coordinate.longitude, group.coordinate.latitude], photoIDs: group.photos.map(\.id),
                                 estimated: group.id.hasPrefix(RecallMapClusterRequest.estimatedPrefix), bundleID: bundle?.id, title: bundle?.title,
                                 bundleChange: offer?.change, bundleCanReset: offer?.canReset ?? false,
                                 day: shownDay?.number, dayLabel: RecallPhotoClustering.dayLabel(group.photos, days: trip.days), localTime: time,
                                 thumbPath: thumb.flatMap { thumbNames.contains($0.lastPathComponent) || (!thumbsSettled && FileManager.default.fileExists(atPath: $0.path)) ? $0.path : nil })
        }
        phases.step("groups")
        return PhotoGroupsResult(tripID: input.tripID, day: day?.id, groups: groups)
    }

    /// 앞 묶음과 합치기 / 뒤 묶음과 합치기 (`RecallDayTimelineView.mergeRuns`, `ArchiveStore.blockEdit`): the block holding
    /// photoID and the next one become one; then the photos coming into the block stand where it stands, or are
    /// offered its place (`placeInBlock`), in the same undo step, with the questions asked under the block.
    private func mergeRun(_ input: RunPhotoParams) async throws -> JournalEditResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        let day = try self.day(input.day, of: trip)
        let name = String(localized: "묶음 합치기")
        var sides: (earlier: [UUID], later: [UUID])?
        var merged: JournalNotebook?
        let edited = try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: nil, name: name) { notebook, _ in
            let runs = RecallDayRuns.make(events: trip.events(day: day).items, times: trip.runTimes(day: day), cells: notebook.cells)
            if let at = runs.runs.firstIndex(where: { $0.photoIDs.contains(input.photoID) }), runs.runs.indices.contains(at + 1) {
                sides = (runs.runs[at].photoIDs, runs.runs[at + 1].photoIDs)
            }
            try notebook.mergeRun(withNext: input.photoID, in: runs.day)
            merged = notebook
        }
        guard let sides, let merged else { return edited }
        func placement(_ photos: [UUID]) -> JournalCell.MapPlacement? {
            guard let photo = photos.first else { return nil }
            return merged.cells.first { JournalPhotoRuns.isRun($0) && $0.photoIDs.contains(photo) }?.mapPlacement
        }
        let (incoming, block) = BlockPlace.mergeSides(sides.earlier, sides.later, placement: placement(sides.earlier + sides.later))
        let placed = try await placeInBlock(incoming, into: block, placement: placement(block), verb: "합친", name: name, trip: trip)
        guard let first = edited.undoToken else { return edited }
        var result = edited
        let token = UUID()
        undoSteps[token] = (name, .together([first] + (placed.undoToken.map { [$0] } ?? []), withdraws: placed.asked.map(\.id)))
        result.undoToken = token
        result.followUps = placed.asked.isEmpty ? nil : placed.asked
        return result
    }

    /// Photos put into a block (`incoming`, into the block that held `block`) take the block's place, or are offered it
    /// (`ArchiveStore.placeInBlock`, `BlockPlace.plan`), with the question asked under the block: 원래 위치로 after a move,
    /// 묶음 위치로 for a photo the owner placed or named, 맞추기 along a spread block. Returns the questions and the undo
    /// step of the places written.
    func placeInBlock(_ incoming: [UUID], times: [UUID: Date] = [:], into block: [UUID], placement: JournalCell.MapPlacement?, verb: String, name: String,
                              trip: OpenTrip) async throws -> (asked: [FollowUpInfo], undoToken: UUID?, handled: Set<UUID>) {
        guard !incoming.isEmpty else { return ([], nil, []) }
        let temporal = snapshot?.temporal
        func photos(_ ids: [UUID]) -> [BlockPlace.Photo] {
            BlockPlace.photos(ids, workspace: trip.workspace, choices: trip.choices, temporal: temporal,
                              estimates: trip.placements.estimates, impossible: trip.placements.impossible)
        }
        // `times`: the times the photos take with a landing, where they differ from the ones they have.
        let arriving = photos(incoming).map { photo in
            times[photo.id].map { BlockPlace.Photo(id: photo.id, time: $0, coordinate: photo.coordinate, kind: photo.kind, reading: photo.reading) } ?? photo
        }
        let kinds = Dictionary(arriving.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        // Under the block, by the first of the photos in capture order.
        let order = trip.photoTimes
        func first(_ ids: [UUID]) -> UUID {
            ids.min { (order[$0] ?? .distantFuture, $0.uuidString) < (order[$1] ?? .distantFuture, $1.uuidString) } ?? incoming[0]
        }
        let records = Dictionary((snapshot?.photos ?? []).map { ($0.id, $0.contentDigest) }, uniquingKeysWith: { first, _ in first })
        func settings(_ targets: [(UUID, GeoCoordinate)]) -> [UUID: PhotoPlaceSetting] {
            BlockPlace.settings(targets, current: { temporal?.placeSetting(for: $0) }, digest: { records[$0] ?? nil })
        }
        func ask(_ ids: [UUID], _ question: String, accept: String, recommends: Bool, _ action: FollowUpAction) -> FollowUpInfo {
            let info = FollowUpInfo(id: UUID(), tripID: trip.workspace.revision.trip.id, photoID: first(ids), question: question,
                                    acceptTitle: accept, declineTitle: String(localized: "그대로"), recommendsAccept: recommends)
            followUps[info.id] = (info, action)
            return info
        }
        switch BlockPlace.plan(incoming: arriving, into: photos(block), placement: placement) {
        case .nothing: return ([], nil, [])
        case .toPlace(let place, let move, let offered):
            var asked: [FollowUpInfo] = [], token: UUID?
            if !move.isEmpty {
                let written = settings(move.map { ($0, place) })
                let before = Dictionary(uniqueKeysWithValues: written.keys.map { ($0, temporal?.placeSetting(for: $0) ?? .recorded) })
                token = try await writePlaces(written, name: name).undoToken
                // `verb` is a Korean literal from the edit; each known one is a whole sentence to localize.
                let moved: String
                switch verb {
                case "합친": moved = String(localized: "합친 사진 \(String(describing: move.count))장을 묶음 위치로 옮겼습니다")
                case "넣은": moved = String(localized: "넣은 사진 \(String(describing: move.count))장을 묶음 위치로 옮겼습니다")
                case "묶음에서 멀리 찍힌": moved = String(localized: "묶음에서 멀리 찍힌 사진 \(String(describing: move.count))장을 묶음 위치로 옮겼습니다")
                default: moved = String(localized: "\(String(describing: verb)) 사진 \(String(describing: move.count))장을 묶음 위치로 옮겼습니다")
                }
                asked.append(ask(move + offered, moved, accept: String(localized: "원래 위치로"), recommends: false, .putBack(before: before, written: written)))
            }
            if !offered.isEmpty {
                asked.append(ask(move + offered, String(localized: "직접 정한 위치나 이름이 있는 사진 \(String(describing: offered.count))장은 그대로 두었습니다. 묶음 위치로 옮길까요?"),
                                 accept: String(localized: "묶음 위치로"), recommends: false,
                                 .places(settings(offered.map { ($0, place) }), name: "묶음 위치 맞추기")))
            }
            return (asked, token, Set(move + offered))
        case .offer(let offers):
            let ids = offers.keys.sorted { $0.uuidString < $1.uuidString }
            // 맞추기 comes first only when what it replaces is the app's estimate: a recorded position is evidence.
            let info = ask(ids, offers.count == 1 ? String(localized: "이 사진 위치도 묶음에 맞출까요?") : String(localized: "이 사진 \(String(describing: offers.count))장 위치도 묶음에 맞출까요?"),
                           accept: String(localized: "맞추기"), recommends: ids.allSatisfy { kinds[$0] == .estimate },
                           .places(settings(ids.compactMap { id in offers[id].map { (id, $0) } }), name: "묶음 위치 맞추기"))
            return ([info], nil, Set(ids))
        }
    }

    /// The owner's answer to a question asked under a block: the accepting button writes its places (one undo step);
    /// 그대로 lets the question go.
    private func answerFollowUp(_ id: UUID, accept: Bool) async throws -> EditResult {
        guard let (_, action) = followUps.removeValue(forKey: id) else { throw ServiceError.notFound("Question \(id)") }
        guard accept else { return EditResult(status: nil, undoToken: nil) }
        switch action {
        case .places(let settings, let name):
            return try await writePlaces(settings, name: name)
        case .clocks(let settings, let name):
            return try await writeClocks(settings, name: name, replaying: false)
        case .putBack(let before, let written):
            // Only a photo still at the place the edit gave it goes back: one placed again since keeps its newer place.
            let temporal = snapshot?.temporal
            let back = before.filter { temporal?.placeSetting(for: $0.key).anchor == written[$0.key]?.anchor }
            return try await writePlaces(back, name: "원래 위치로")
        }
    }

    /// 이날 타지 않은 이동 수단 (`RecallDayModeChoices`): each mode a day can rule out, whether it is set, and whether the
    /// whole trip rules it out (then it shows set and is changed in 여행 편집).
    private func dayModes(tripID: UUID, dayID: String) async throws -> DayModesResult {
        let trip = try await loadTrip(tripID, reloading: false)
        let day = try self.day(dayID, of: trip)
        let chosen = trip.workspace.unusedModes(onDay: day.id), whole = trip.workspace.unusedModes
        return DayModesResult(editable: !trip.workspace.isHistorical, choices: TripTravelFacts.choices.map { mode in
            DayModeChoice(mode: mode.rawValue, title: RecallUnknownHopText.choiceTitle(mode), unused: whole.contains(mode) || chosen.contains(mode),
                          wholeTrip: whole.contains(mode),
                          help: whole.contains(mode) ? String(localized: "여행 편집에서 바꿉니다") : String(localized: "켜 두면 이날의 이동은 이 수단으로 보지 않습니다"))
        })
    }

    /// Saves one day's ruled-out modes (`ArchiveStore.setDayUnusedModes`), one undo step "이동 수단 바꾸기"; the day's route is
    /// worked out again once, a moment after the last change, one day at a time, after whatever route work runs.
    private func setDayUnusedModes(_ modes: Set<TravelMode>, tripID: UUID, dayID: String,
                                   name: String = String(localized: "이동 수단 바꾸기")) async throws -> EditResult {
        let session = try openSession()
        let trip = try await loadTrip(tripID, reloading: false)
        guard !trip.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 분석의 여행은 바꿀 수 없습니다.")) }
        let day = try self.day(dayID, of: trip)
        let previous = trip.workspace.unusedModes(onDay: day.id)
        guard modes != previous else { return EditResult(status: nil, undoToken: nil) }
        do { _ = try await session.saveDayUnusedModes(tripID: tripID, day: day, modes: modes, days: trip.days) }
        catch { throw ServiceError(kind: "failed", message: String(localized: "이날 이동 수단을 저장하지 못했습니다") + " · " + OwnerErrorText(error).message) }
        opened[tripID] = nil
        dayModeDays[tripID, default: []].insert(day.id)
        dayModeRecalculation?.cancel()
        dayModeRecalculation = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await self?.recalculateDayModeDays()
        }
        let token = UUID(); undoSteps[token] = (name, .dayModes(tripID: tripID, dayID: day.id, modes: previous))
        return EditResult(status: nil, undoToken: token)
    }

    /// The changed days, earliest first, each alone so the rest of the trip keeps its roads (`analyzeSelectedTrip(restrictingTo:)`).
    private func recalculateDayModeDays() async {
        while let (tripID, days) = dayModeDays.first(where: { !$0.value.isEmpty }) {
            if job != nil { try? await Task.sleep(for: .milliseconds(500)); if Task.isCancelled { return }; continue }
            guard let session, let trip = try? await loadTrip(tripID, reloading: true), !trip.workspace.isHistorical,
                  let day = trip.days.filter({ days.contains($0.id) }).min(by: { $0.interval.start < $1.interval.start }) else {
                dayModeDays[tripID] = nil; continue
            }
            dayModeDays[tripID]?.remove(day.id)
            if dayModeDays[tripID]?.isEmpty == true { dayModeDays[tripID] = nil }
            let roads = await OpenStreetMapAreaSource.currentWithin().withoutPublicServer()
            _ = try? startRoutePass(session: session, tripID: tripID, title: trip.workspace.revision.trip.title,
                                    scope: RouteScope(day: day), roads: roads)
        }
    }

    /// The Mac's `RecallPhotoContextEvidenceView`, as the words it shows: the line under the visit and the lines of 묶은 근거.
    nonisolated static func visitContext(_ context: RecallPhotoEpisodeContext, hasMissingGPS: Bool, days: [TripRecallDay], fallbackZone: String,
                                         materials: [UUID: String]) -> MapVisitContext {
        let source: String
        if context.basis == .stationVicinity { source = String(localized: "시간표의 역 위치") }
        else if context.basis == .landmarkVisit { source = String(localized: "사진 위치와 머문 시간") }
        else if context.basis.isWaterRoute { source = String(localized: "공개 항로 후보") }
        else { source = context.basis.isReviewed ? String(localized: "사용자 검토") : String(localized: "Google Timeline 해석") }
        func zone(_ time: Date) -> String { (days.first { $0.contains(time) }).map { $0.timeZoneID(at: time, fallback: fallbackZone) } ?? fallbackZone }
        var lines = ["\(source) · \(ClockReadings.local(context.start, zoneID: zone(context.start))) ~ \(ClockReadings.local(context.end, zoneID: zone(context.end)))"]
        if context.basis.isMovement, context.mode != .unknown { lines.append(String(localized: "사용자 검토 교통수단: \(PhotoInfoText.label(context.mode.rawValue))")) }
        if context.basis.isWaterRoute {
            if let note = context.reviewReason { lines.append(note) }
            lines.append(context.sourcePath)
        } else if let note = context.reviewReason { lines.append(String(localized: "검토 메모: \(note)")) }
        if context.basis == .stationVicinity {
            lines.append(String(localized: "사진 GPS를 역 위치와 대조했습니다. 탑승이나 역 안에서의 이동을 확인한 기록은 아닙니다."))
            lines.append(context.sourcePath)
        }
        if hasMissingGPS { lines.append(String(localized: "GPS가 없는 사진은 시각으로만 연결했습니다. 사진에 위치를 새로 저장하지 않았습니다.")) }
        let title = materials[context.sourceID].map { TripEditing.evidenceTitle($0) }
        if let title { lines.append(String(localized: "가져온 자료: \(title)")) }
        lines.append(String(localized: "겹치는 단서는 임의로 고르지 않습니다. 제목과 시각 연결은 탐색용이며 사진의 원래 시각·위치 근거는 사진 정보에 유지됩니다."))
        return MapVisitContext(basis: context.basis.rawValue, source: source, headline: String(localized: "\(source) 단서 · 장소·동선 확정 아님"), details: lines,
                               evidenceID: title == nil ? nil : context.sourceID, evidenceTitle: title)
    }

    /// 지도 표시 > 연결한 장소·랜드마크 (`RecallTripMapView` placeGroups): the named places the photos were taken at, one
    /// pin per named point with each visit's photos. A day's map (`day`), or the trip's with `includedDays`; `until` is
    /// the time cursor (seconds since 1970), photos after it left out.
    private func mapPlaces(_ input: MapPlacesParams) async throws -> MapPlacesResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        let days: [TripRecallDay] = try input.day.map { [try self.day($0, of: trip)] } ?? trip.days
        let scope = RecallMapDayScope(days: days, included: input.day == nil ? input.includedDays.map(Set.init) : nil)
        let photos = trip.workspace.photos.filter { photo in
            guard let time = photo.time, scope.contains(time) else { return false }
            return input.until.map { time.timeIntervalSince1970 <= $0 } ?? true
        }
        let workspace = trip.workspace
        let materials = Dictionary(((try await currentSnapshot(refreshing: false)).0.temporal.sources).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let chapters = !workspace.isHistorical && !workspace.isAnalysisStale ? trip.tripAirports.chapters : [:]
        let visits = try RecallMapPlaceGroup.groups(photos: photos, timeZoneID: workspace.revision.trip.timeZoneID,
            contexts: RecallPhotoEpisodeContext.sources(in: workspace, reviews: trip.reviews, reviewedMap: trip.presentation.map,
                                                        landmarks: trip.landmarks),
            days: days, airportChapters: chapters)
        let pins = RecallMapPlacePin.groupVisits(visits).map { pin in
            MapPlacePin(title: pin.title, coordinates: [pin.coordinate.longitude, pin.coordinate.latitude], photoCount: pin.photoCount,
                        visits: pin.visits.map { visit in
                            MapPlaceVisit(id: visit.id, title: visit.title, basis: visit.basis, photoIDs: visit.photoGroup.photos.map(\.id),
                                          start: visit.photoGroup.photos.first?.time, end: visit.photoGroup.photos.last?.time,
                                          context: visit.context.map { Self.visitContext($0, hasMissingGPS: visit.photoGroup.photos.contains { $0.coordinate == nil },
                                                                                       days: days, fallbackZone: workspace.revision.trip.timeZoneID,
                                                                                       materials: materials) })
                        })
        }
        // The 위치 the owner put in and the landmarks they said 맞아요 to (`RecallPlaceMapMark`): solid marks beside the photo pins.
        let stops = TripPlaceStop.current(try await openSession().tripPlaceStopRevisions(tripID: input.tripID)).filter { scope.contains($0.time) }
            .map { MapPlaceMark(id: "stop:\($0.id)", title: $0.title, coordinates: [$0.longitude, $0.latitude], time: $0.time,
                                symbol: Self.placeStopSymbol($0.kind)) }
        let landmarks = (trip.landmarks?.visits ?? []).filter { $0.isConfirmed && scope.contains($0.start) }
            .map { MapPlaceMark(id: "landmark:\($0.id)", title: $0.shownTitle, coordinates: [$0.longitude, $0.latitude], time: $0.start,
                                symbol: "building.columns") }
        return MapPlacesResult(pins: pins, marks: stops + landmarks)
    }

    /// The day's photo runs as its itinerary shows them now: the app's groups cut by the record's blocks.
    private func dayRuns(tripID: UUID, dayID: String) async throws -> RecallDayRuns {
        let trip = try await loadTrip(tripID, reloading: false)
        let day = try self.day(dayID, of: trip)
        let journals = try await openSession().journalSnapshot()
        let cells = journals.days.first { $0.tripID == tripID && $0.day == day.id }.flatMap { journals.revision(for: $0.id)?.cells } ?? []
        return RecallDayRuns.make(events: trip.events(day: day).items, times: trip.workspace.isHistorical ? [:] : trip.runTimes(day: day), cells: cells)
    }
    /// The day's photos from `first` to `last` in day order, either way round (the 새 묶음 bar's range).
    static func range(_ first: UUID, _ last: UUID, in runs: RecallDayRuns) -> [UUID] {
        guard let a = runs.position[first], let b = runs.position[last] else { return [] }
        return Array(runs.day.photoIDs[min(a, b)...max(a, b)])
    }
    /// Why the day would refuse the photos chosen for a new block (`RecallDayTimelineView.newRunRefusal`), said on the bar.
    static func newRunRefusal(_ range: [UUID], runs: RecallDayRuns, trip: OpenTrip) -> String? {
        if range.isEmpty { return String(localized: "묶을 사진을 고르세요.") }
        if range.contains(where: { trip.dayPlacements[$0] != nil }) { return String(localized: "다른 날에서 옮긴 사진은 이날 묶음에 넣을 수 없습니다.") }
        return JournalPhotoRuns.makeRunRefusal(Set(range), runs: runs.runs)
    }

    /// The 묶음 items of 사진 옵션 for one photo of the day (`RecallDayTimelineView.runOptions`): start a new block here (the
    /// bar then asks which photos, from `firstPhotoID` to `lastPhotoID` at first), of the photos up to the picked ones,
    /// merge with the block beside it at its edge, make it its block's cover, take the block apart. Items that do not
    /// apply are left out; none for a past version or a photo moved here from another day.
    private func runOptions(_ input: RunOptionsParams) async throws -> RunOptionsResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard !trip.workspace.isHistorical else { return RunOptionsResult(items: []) }
        let day = try self.day(input.day, of: trip)
        let journals = try await openSession().journalSnapshot()
        let cells = journals.days.first { $0.tripID == input.tripID && $0.day == day.id }.flatMap { journals.revision(for: $0.id)?.cells } ?? []
        let runs = RecallDayRuns.make(events: trip.events(day: day).items, times: trip.runTimes(day: day), cells: cells)
        let id = input.photoID, placed = trip.dayPlacements
        guard placed[id] == nil, let run = runs.runs.firstIndex(where: { $0.photoIDs.contains(id) }) else { return RunOptionsResult(items: []) }
        let photos = runs.runs[run].photoIDs, owner = runs.runs[run].cellID, position = runs.position
        var items: [RunOption] = []
        items.append(RunOption(action: "newRun", title: String(localized: "여기서 새 묶음 시작"),
                               firstPhotoID: id, lastPhotoID: photos.first == id ? id : photos.last))
        let picked = (input.picked ?? []).filter { position[$0] != nil && $0 != id }
        if !picked.isEmpty, let at = position[id] {
            let ends = picked.compactMap { position[$0] } + [at]
            let lo = ends.min()!, hi = ends.max()!
            items.append(RunOption(action: "newRun", title: String(localized: "고른 사진까지 \(String(describing: hi - lo + 1))장을 새 묶음으로"),
                                   firstPhotoID: runs.day.photoIDs[lo], lastPhotoID: runs.day.photoIDs[hi]))
        }
        if photos.first == id, run > 0, !runs.runs[run - 1].photoIDs.isEmpty,
           !(runs.runs[run - 1].photoIDs + photos).contains(where: { placed[$0] != nil }) {
            items.append(RunOption(action: "mergeRun", title: String(localized: "앞 묶음과 합치기"), photoID: runs.runs[run - 1].photoIDs.first))
        }
        if photos.last == id, run + 1 < runs.runs.count, !photos.isEmpty,
           !(photos + runs.runs[run + 1].photoIDs).contains(where: { placed[$0] != nil }) {
            items.append(RunOption(action: "mergeRun", title: String(localized: "뒤 묶음과 합치기"), photoID: photos.first))
        }
        if let owner {
            if let cell = cells.first(where: { $0.id == owner }), cell.coverPhotoID != id {
                items.append(RunOption(action: "setCover", title: String(localized: "대표 사진으로"), photoID: id, cellID: owner))
            }
            items.append(RunOption(action: "unmakeRun", title: String(localized: "묶음 풀기"), cellID: owner))
        }
        return RunOptionsResult(items: items)
    }

    /// One edit of a day's record made in the itinerary, saved at once, as the Mac app's itinerary writes:
    /// the record is opened (made when the day has none, `startJournalTravelDay`), given blocks the first time
    /// (one per group of the day's photos, `JournalTimeline`), its owner's photo blocks kept runs in capture
    /// order, the edit made and the record saved on the revision it was read at (`ArchiveStore.saveJournalEditor`).
    /// `edit` gets the capture times of the trip's photos, which place a memo in front of a photo.
    func editJournal(tripID: UUID, dayID: String, expected: UUID?, cellID: UUID?, name: String? = nil,
                             _ edit: (inout JournalNotebook, [UUID: Date]) throws -> Void) async throws -> JournalEditResult {
        let session = try openSession()
        let trip = try await loadTrip(tripID, reloading: false)
        let day = try self.day(dayID, of: trip)
        guard !trip.workspace.isHistorical else {
            throw ServiceError(kind: "readOnly", message: String(localized: "지난 분석의 여행에는 기록을 쓸 수 없습니다."))
        }
        let workspace = try await session.startJournalTravelDay(tripID: tripID, day: day)
        let revision = workspace.revision
        if let expected, expected != revision.id {
            // Only revisions written outside the editor since (photos taken out or given back) are gone on from.
            let state = try await session.journalSnapshot()
            guard state.followsWithoutWriting(journalID: workspace.day.id, from: expected) else { throw JournalError.changed }
        }
        var notebook: JournalNotebook
        if let cells = revision.cells {
            notebook = try JournalNotebook(cells: cells)
        } else {
            let (snapshot, _) = try await currentSnapshot(refreshing: false)
            let records = snapshot.metadataByID
            let timeline = JournalTimeline.cells(photoIDs: revision.photoIDs, zoneID: workspace.day.timeZoneID, workspace: trip.workspace,
                                                 metadata: { records[$0] }, zoneDays: trip.days)
            notebook = try JournalNotebook.started(narrative: revision.narrative, photoIDs: revision.photoIDs, knowledgeIDs: revision.knowledgeIDs,
                                                   visitIDs: revision.visitIDs, routeIDs: revision.routeIDs ?? [], timeline: timeline)
        }
        let runTimes = trip.runTimes(day: day)
        notebook = notebook.runsInOrder(times: runTimes, sources: revision.sources) ?? notebook
        let before = notebook.cells
        try edit(&notebook, trip.photoTimes)
        try notebook.validate(in: revision.sources)
        notebook = notebook.runsInOrder(times: runTimes, sources: revision.sources) ?? notebook
        let tripTitle = trip.workspace.revision.trip.title
        let title = JournalItineraryTitle.saved(JournalItineraryTitle.opened(revision.title, tripTitle: tripTitle, dayNumber: day.number),
                                                tripTitle: tripTitle, displayDate: workspace.day.displayDate)
        let saved = try await session.saveJournalNotebook(journalID: workspace.day.id, expectedRevisionID: revision.id, title: title, notebook: notebook)
        // The day strip's dot follows what is written.
        if let state = try? await session.journalSnapshot() { opened[tripID]?.journalDays = state.writtenDays(tripID: tripID) }
        // ⌘Z puts the record's blocks back as they were before this edit (the Mac's draft undo, one step per edit).
        let token = UUID()
        undoSteps[token] = (name ?? String(localized: "기록 편집"), .notebook(tripID: tripID, dayID: dayID, cells: before))
        return JournalEditResult(journalID: workspace.day.id, revisionID: saved.id, cellID: cellID, undoToken: token)
    }

    /// One move's line in the itinerary: a hop the directions draw (planned), one they leave out (open, with
    /// the modes that would put it on the map and the "?" reason when the plan gave one), or a route the owner drew.
    private static func entry(_ hop: RecallHop, from: String?, trip: OpenTrip, day: TripRecallDay, fallback: String) -> ItineraryEntry {
        let zone = day.timeZoneID(at: hop.start, fallback: fallback)
        var entry = ItineraryEntry(id: hop.rowKey, kind: "hop", start: hop.start, end: hop.end,
            localStart: clock(hop.start, zone: zone), localEnd: clock(hop.end, zone: day.timeZoneID(at: hop.end, fallback: fallback)),
            symbol: "arrow.right", photoIDs: [], group: nil, contextID: nil, placeID: nil, placeTitle: nil,
            fromTimeZoneID: nil, toTimeZoneID: nil)
        var info = HopInfo(movementID: hop.movementID, fromRow: from, keepsModeInReview: hop.keepsModeInReview)
        switch hop {
        case .planned(let request):
            info.kind = "planned"; info.requestID = request.id; info.stageID = request.stageID
            info.mode = request.mode.rawValue; info.chosen = request.humanSelectedMode
        case .open(let movement, let meters, let drawn, _):
            info.kind = "open"; info.meters = meters
            info.choices = RecallDayHops.choices.filter(drawn.contains).map(\.rawValue)
            if let unrouted = trip.unrouted[movement.id] {
                info.unknownReason = unrouted.reason.sentence; info.acceptsMode = unrouted.acceptsMode
            }
        case .drawn(let route):
            info.kind = "drawn"; info.routeID = route.routeID; info.mode = route.mode.rawValue
            info.look = route.look.rawValue; info.meters = route.meters
        }
        if let ends = hop.ends {
            info.departs = [ends.departs.latitude, ends.departs.longitude]; info.arrives = [ends.arrives.latitude, ends.arrives.longitude]
            if info.meters == nil { info.meters = GeoMath.distance(ends.departs, ends.arrives) }
        }
        // 자동 경로로 되돌리기 applies only where the owner drew, pinned or staged something (`MenuState.reverts`).
        if let movementID = hop.movementID {
            let parts = ownerParts(trip, movementID: movementID, start: hop.start, end: hop.end)
            info.reverts = parts.ownerRouteID != nil || parts.earlier || parts.stages
        } else {
            info.reverts = false
        }
        entry.hop = info
        return entry
    }

    /// A hop row's own words as the Mac app's itinerary writes them (`RecallHopRow`): when, where, how far,
    /// the mode it shows and the map's line beside it. Read from what the core holds: the owner's chosen mode,
    /// the plan's drawn trains, flights and ferries, the inferred rail lines and the plan's "?".
    private static func hopWords(_ hop: RecallHop, from: String?, to: String?, trip: OpenTrip, day: TripRecallDay,
                                 fallback: String, legs: [RecallHop] = [], span: DateInterval? = nil) -> HopWords {
        let zone = day.timeZoneID(at: hop.start, fallback: fallback), endZone = day.timeZoneID(at: hop.end, fallback: fallback)
        let times = RecallHopCaption.times(span?.start ?? hop.start, span?.end ?? hop.end, zoneID: zone, endZoneID: endZone)
        let names = (from: from ?? (hop.start < day.interval.start ? String(localized: "전날") : nil),
                     to: to ?? (hop.end > day.interval.end ? String(localized: "다음 날") : nil))
        let places = RecallHopPlaces.text(from: names.from, to: names.to)
        struct Reading { var mode: TravelMode; var meters: Double; var look: RecallHopLook; var ride: String? }
        func reading(of hop: RecallHop) -> Reading {
            let current: TravelMode?, drawn: TravelMode?, guess: TravelMode?, meters: Double, unconnected: Bool
            var look: RecallHopLook? = nil
            switch hop {
            case .planned(let request):
                // The owner's choice; a train, flight, ferry or 기타 move is drawn by the core itself. A walk, drive or
                // ride is drawn only by a road saved on this computer, which this reading does not hold yet: "?".
                let saved = request.humanSelectedMode ? request.mode : nil
                let local = RecallLocalLines.isLocal(request, mode: request.mode) ? request.mode : nil
                // A walk, drive or ride is drawn by a road saved in the library (the Mac's `savedRoadMode`): its row says that mode.
                let road = [TravelMode.walking, .road, .cycling].contains(request.mode) ? Self.savedRoadMode(request, trip: trip) : nil
                current = saved ?? local ?? road; drawn = local ?? road
                guess = RecallHopRead.guess(request.mode)
                meters = zip(request.points, request.points.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0.coordinate, $1.1.coordinate) }
                unconnected = false
            case .open(let movement, let distance, _, _):
                current = nil; drawn = nil
                guess = RecallHopRead.guess(movement.modeAlternatives.first { $0 != .unknown })
                meters = distance
                unconnected = trip.unrouted[movement.id] != nil
            case .drawn(let route):
                current = route.mode; drawn = route.mode; guess = route.mode; meters = route.meters; unconnected = false
                look = route.look
            }
            let read = RecallHopRead.row(current: current, drawn: drawn, shown: hop.drawnRoute == nil ? Self.drawnHop(hop, trip: trip) : nil, guess: guess, unconnected: unconnected)
            let mode = read.mode
            // A train or bus ride the place store named says its line and stops in place of the two places (`RecallDayTimelineView.reading`).
            let ride = mode == .rail ? hop.movementID.flatMap { id in trip.railLines.first { $0.movementID == id && $0.end > $0.start }?.line?.text }
                : mode == .road ? hop.movementID.flatMap { id in trip.transitLabels.first { $0.movementID == id }?.label.text } : nil
            return Reading(mode: mode, meters: meters, look: look ?? read.look, ride: ride)
        }
        var one = reading(of: hop)
        if !legs.isEmpty {
            // The mode and the line's name the legs agree on, else "?" (the Mac's `ride(_:)`); the whole distance; the least certain look.
            let all = [one] + legs.map(reading(of:))
            let agreed = all.allSatisfy { $0.mode == one.mode }
            one = Reading(mode: agreed ? one.mode : .unknown, meters: all.reduce(0) { $0 + $1.meters },
                          look: RecallHopLook.weakest(all.map(\.look)) ?? .unknown,
                          ride: all.allSatisfy { $0.ride == one.ride } ? one.ride : nil)
        }
        let mode = one.mode, meters = one.meters, ride = one.ride
        let held = mode == .flight && TaxiHops.heldInAir(meters: meters, seconds: hop.end.timeIntervalSince(hop.start))
        let distance = held ? "" : RecallHopCaption.distance(PlannedRouteText.distance(meters), other: nil)
        let route = ride ?? (mode == .flight ? RecallHopPlaces.flown(places) : places)
        return HopWords(times: times, route: route, distance: distance, mode: mode.rawValue,
                        modeTitle: RecallUnknownHopText.choiceTitle(mode), look: one.look.rawValue,
                        caption: RecallHopCaption.text(times: times, places: route, distance: distance))
    }

    /// The mode of the road saved for a planned hop's move that the map draws over it (`ArchiveStore.savedRoadMode`).
    private static func savedRoadMode(_ request: RecallOnlineRoadPlan.Request, trip: OpenTrip) -> TravelMode? {
        guard let road = trip.presentation.map.map.layers.first(where: {
            $0.movementID == request.movementID && $0.roadProposalID != nil && $0.geometry.count >= 2 && $0.start < request.end && $0.end > request.start
        })?.roadMode else { return nil }
        switch road {
        case .walking: return .walking
        case .cycling: return .cycling
        case .driving: return .road
        }
    }

    /// What the map draws over a hop's move: the mode and how sure the line is (`ArchiveStore.drawnHop`, without a route the owner drew).
    private static func drawnHop(_ hop: RecallHop, trip: OpenTrip) -> (mode: TravelMode, look: RecallHopLook)? {
        guard let movementID = hop.movementID else { return nil }
        let rides = trip.railLines.filter { $0.end > $0.start }
        func underRide(_ layer: RecallMapLayer) -> Bool {
            layer.kind == .unreviewedHypothesis && rides.contains { $0.start <= layer.start.addingTimeInterval(60) && $0.end >= layer.end.addingTimeInterval(-60) }
        }
        if let route = trip.presentation.map.map.layers.first(where: {
            $0.movementID == movementID && $0.kind != .sampleTrace && $0.geometry.count >= 2 && $0.start < hop.end && $0.end > hop.start
                && ($0.travelMode != nil || $0.isUnreviewedFlightHop) && !underRide($0)
        }) {
            if route.isUnreviewedFlightHop { return (.flight, .inferred) }
            if let mode = route.travelMode { return (mode, route.kind == .unreviewedHypothesis ? .inferred : .observed) }
        }
        if rides.contains(where: { $0.movementID == movementID }) { return (.rail, .inferred) }
        return nil
    }

    /// One itinerary entry as the screen reads it.
    private static func entry(_ event: RecallEvent, day: TripRecallDay, fallback: String) -> ItineraryEntry {
        let zone = day.timeZoneID(at: event.start, fallback: fallback)
        let times = (start: clock(event.start, zone: zone), end: clock(event.end, zone: zone))
        switch event.content {
        case .timeZone(let change):
            return ItineraryEntry(id: event.id, kind: "timeZone", start: event.start, end: event.end, localStart: times.start,
                localEnd: times.end, symbol: event.symbol, photoIDs: [], group: nil, contextID: nil, placeID: nil, placeTitle: nil,
                fromTimeZoneID: change.fromTimeZoneID, toTimeZoneID: change.toTimeZoneID)
        case .photos(let photos, let episode):
            let chapter = event.placeChapter
            return ItineraryEntry(id: event.id, kind: "photos", start: event.start, end: event.end, localStart: times.start,
                localEnd: times.end, symbol: event.symbol, photoIDs: photos.map(\.photoID), group: episode?.kind.rawValue,
                contextID: event.photoContextID, placeID: chapter?.id, placeTitle: chapter?.title,
                fromTimeZoneID: nil, toTimeZoneID: nil)
        }
    }

    // MARK: Photo

    /// photo.thumbs: each photo's small JPEG, made from its stored 640 px preview and kept in the preview folder (not the library).
    private func thumbs(photoIDs: [UUID], size requested: Int) async throws -> ThumbsResult {
        let session = try openSession()
        let size = min(max(requested, 64), 640)
        let folder = previewDirectory.appendingPathComponent("thumbs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = session.url
        // One listing instead of a file-system question per photo (copies from an earlier visit are most of a day's batch; on
        // Windows each question is a slow call).
        let made = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        // The library's own 640 px thumbnails, by name: a photo with none is made from its original, not left blank.
        let stored = await thumbnailNames(of: library)
        let items = await withTaskGroup(of: (Int, ThumbsResult.Item).self) { group -> [ThumbsResult.Item] in
            var results = [ThumbsResult.Item?](repeating: nil, count: photoIDs.count)
            var next = 0
            func start() {
                guard next < photoIDs.count else { return }
                let index = next, id = photoIDs[next]; next += 1
                let small = folder.appendingPathComponent("\(id.uuidString)-\(size).jpg", isDirectory: false)
                if made.contains(small.lastPathComponent) {
                    group.addTask(priority: .utility) { (index, .init(photoID: id, path: Self.nativePath(small.path))) }
                } else if stored.contains("\(id.uuidString).jpg") || FileManager.default.fileExists(atPath: library.appendingPathComponent("Thumbnails/\(id.uuidString).jpg", isDirectory: false).path) {
                    // Below the day reads and the itinerary, which a tile's copy must never hold up.
                    group.addTask(priority: .utility) {
                        let stored = library.appendingPathComponent("Thumbnails/\(id.uuidString).jpg", isDirectory: false)
                        guard let data = SmallThumbnail.jpeg(fromFile: stored, maxPixelSize: size),
                              (try? ReplaceableFile.write(data, to: small)) != nil else { return (index, .init(photoID: id, path: nil, reason: "unreadable")) }
                        return (index, .init(photoID: id, path: Self.nativePath(small.path)))
                    }
                } else {
                    // No stored thumbnail: the picture on screen is the point, so this is not held below the other reads.
                    group.addTask(priority: .userInitiated) {
                        do {
                            guard let preview = try await session.photoDisplayPreview(photoID: id, maxPixelSize: size) else {
                                return (index, .init(photoID: id, path: nil, reason: "noOriginal"))
                            }
                            guard let data = PlatformImageJPEG.data(preview.image, quality: 0.8),
                                  (try? ReplaceableFile.write(data, to: small)) != nil else { return (index, .init(photoID: id, path: nil, reason: "unreadable")) }
                            return (index, .init(photoID: id, path: Self.nativePath(small.path)))
                        } catch { return (index, .init(photoID: id, path: nil, reason: "unreadable")) }
                    }
                }
            }
            for _ in 0..<4 { start() }
            while let (index, item) = await group.next() { results[index] = item; start() }
            return results.compactMap { $0 }
        }
        return ThumbsResult(thumbs: items)
    }

    private func preview(photoID: UUID, maxPixelSize: Int) async throws -> PreviewResult {
        let session = try openSession()
        let thumb = session.url.appendingPathComponent("Thumbnails/\(photoID.uuidString).jpg", isDirectory: false)
        let stored = FileManager.default.fileExists(atPath: thumb.path) ? thumb.path : nil
        // A preview already made at this size is the answer again (the photo list asks for the same photo on every visit);
        // the original is not read or decoded a second time.
        let size = min(max(maxPixelSize, 64), 8192)
        let made = previewDirectory.appendingPathComponent("\(photoID.uuidString)-\(size).jpg", isDirectory: false)
        if FileManager.default.fileExists(atPath: made.path) {
            #if canImport(ImageIO)
            return PreviewResult(photoID: photoID, path: made.path, isStoredPreview: false)
            #else
            return PreviewResult(photoID: photoID, path: Self.nativePath(made.path), isStoredPreview: false)
            #endif
        }
        #if canImport(ImageIO)
        if let preview = try await session.photoDisplayPreview(photoID: photoID, maxPixelSize: size), !preview.isStoredPreview {
            try FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)
            let file = previewDirectory.appendingPathComponent("\(photoID.uuidString)-\(size).jpg", isDirectory: false)
            guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw ServiceError(kind: "preview", message: "Could not write the preview.")
            }
            CGImageDestinationAddImage(destination, preview.image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ServiceError(kind: "preview", message: "Could not write the preview.") }
            return PreviewResult(photoID: photoID, path: file.path, isStoredPreview: false)
        }
        #else
        // Off the Mac the original is decoded the same way and written with the portable JPEG encoder.
        if let preview = try await session.photoDisplayPreview(photoID: photoID, maxPixelSize: size), !preview.isStoredPreview,
           let data = PlatformImageJPEG.data(preview.image, quality: 0.85) {
            try FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)
            let file = previewDirectory.appendingPathComponent("\(photoID.uuidString)-\(size).jpg", isDirectory: false)
            try ReplaceableFile.write(data, to: file)
            return PreviewResult(photoID: photoID, path: Self.nativePath(file.path), isStoredPreview: false)
        }
        #endif
        return PreviewResult(photoID: photoID, path: stored, isStoredPreview: true)
    }

    /// The bundled airport catalog, checked against its manifest as the Mac app checks it (`AirportResource`).
    static func airportCatalog(_ folder: URL) throws -> AirportCatalog {
        struct Manifest: Decodable { let assetSHA256: String; let bytes: Int }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appendingPathComponent("Manifest.json")))
        let data = try Data(contentsOf: folder.appendingPathComponent("Airports.json"))
        guard data.count == manifest.bytes, FileDigest.sha256(data) == manifest.assetSHA256 else {
            throw ServiceError(kind: "resources", message: "The airport catalog does not match its manifest.")
        }
        return try AirportCatalog(data: data)
    }

    // MARK: Writing answers

    private static func optionalParams<P: Decodable>(_ type: P.Type, _ value: JSONValue?) throws -> P? {
        guard let value, value != .null else { return nil }
        do { return try RPC.decoder.decode(P.self, from: RPC.encoder.encode(value)) }
        catch { throw ServiceError.invalidParams("The params do not fit this method: \(error)") }
    }

    static func params<P: Decodable>(_ type: P.Type, _ value: JSONValue?) throws -> P {
        guard let params = try optionalParams(type, value) else { throw ServiceError.invalidParams("This method needs params.") }
        return params
    }

    /// Whether Foundation can read named time zones: always off Linux; there the files under /usr/share/zoneinfo must exist.
    static let hasSystemTimeZoneData: Bool = {
        #if os(Linux)
        return FileManager.default.fileExists(atPath: "/usr/share/zoneinfo/Etc/UTC") && FileManager.default.fileExists(atPath: "/usr/share/zoneinfo/Asia/Seoul")
        #else
        return true
        #endif
    }()

    static func success<R: Encodable & Sendable>(_ result: R) -> @Sendable (JSONValue) throws -> Data {
        { id in try RPC.encoder.encode(RPC.Success(id: id, result: result)) }
    }

    static func failure(id: JSONValue, _ error: ServiceError) -> Data {
        var data = ["kind": error.kind]
        if let suggestion = error.suggestion { data["suggestion"] = suggestion }
        if let technical = error.technical { data["technical"] = technical }
        if let recovery = error.recovery { data["recovery"] = recovery }
        let body = RPC.Failure.Body(code: error.code, message: error.message, data: data)
        return (try? RPC.encoder.encode(RPC.Failure(id: id, error: body)))
            ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Could not write the error."}}"#.utf8)
    }

    /// "14:05" in the zone the photo was taken in. One calendar per zone is kept: a formatter made for each photo was most of a day's photo list.
    static func clock(_ date: Date, zone: String) -> String {
        let calendar = ClockCalendars.calendar(for: zone)
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0
        return (hour < 10 ? "0" : "") + String(hour) + ":" + (minute < 10 ? "0" : "") + String(minute)
    }
}

/// Gregorian calendars by zone name, for `TrailbackService.clock`.
enum ClockCalendars {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Calendar] = [:]
    static func calendar(for zone: String) -> Calendar {
        lock.lock(); defer { lock.unlock() }
        if let known = cache[zone] { return known }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? TimeZone(secondsFromGMT: 0)!
        if cache.count > 400 { cache.removeAll() }
        cache[zone] = calendar
        return calendar
    }
}

extension String {
    /// The text as one composed form (NFC) for the screen: a name that came from the Mac's file system (decomposed Hangul) or from
    /// another system shows as the same letters. Only text shown is composed; paths and what is stored or compared are left as they are.
    var composed: String { precomposedStringWithCanonicalMapping }
}

/// Work that touches only values it was handed, run off the service's line; the caller vouches for that.
struct UncheckedWork<T>: @unchecked Sendable {
    private let work: () -> T
    init(_ work: @escaping () -> T) { self.work = work }
    func run() -> T { work() }
}
