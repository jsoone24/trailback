import Foundation

public actor LibrarySession {
    public nonisolated let url: URL
    public nonisolated let migrationBackupURL: URL?
    public nonisolated let manifest: LibraryManifest
    let database: Database
    /// The day records as `journalSnapshot` read them, for that library state: reading every day's revisions took 160 ms
    /// on a 127-day library, and the itinerary asks on each day switch.
    var journalSnapshotCache: (stamp: Database.ReadSnapshot, snapshot: JournalSnapshot)?
    var tripJournalCache: (stamp: Database.ReadSnapshot, tripID: UUID, snapshot: JournalSnapshot)?
    var previewWorkspaceCache: (snapshot: Database.ReadSnapshot, workspace: TripWorkspace)?
    /// One trip's road proposals as `routingSnapshot(tripID:analysisID:)` read them, for that library state.
    var tripRoutingCache: (stamp: Database.ReadSnapshot, tripID: UUID, analysisID: UUID?, snapshot: RoutingSnapshot)?
    /// Photo-location sources already checked against their retained bytes (`verifyTripPhotoGPSSources`).
    var verifiedPhotoEvidence: [UUID: String] = [:]
    /// A track source (GPX, Google timeline) whose retained bytes were parsed and found to give exactly its stored points, by the
    /// same record as `verifiedPhotoEvidence` keeps (prefixed `track-`), in this session or an earlier launch.
    var verifiedTrackSupport: [UUID: String] = [:]
    /// Where those checks are kept between launches (`VerifiedPhotoEvidence`).
    var verifiedEvidenceDirectory: URL? = VerifiedPhotoEvidence.directory
    func useVerifiedEvidenceCache(at directory: URL?) { verifiedEvidenceDirectory = directory }
    /// How many times this session parsed photo-location evidence to check it.
    var photoEvidenceParses = 0
    var overviewRoadInventory: (stamp: Database.ReadSnapshot, revision: UUID, analysis: UUID,
        records: [RecallRouteCoverage], sources: RoadSourceChecks)?
    var previewRoadSources: (stamp: Database.ReadSnapshot, checks: RoadSourceChecks)?
    var networkCache: (key: RetainedRoadNetworkKey, graph: RoadNetwork)?
    /// What the routing steps read again and again while the library is unchanged (`RoutingMemo`).
    var routingMemo = RoutingMemo()
    /// How many threads the routing steps match on (`RoutingTuning.workers`); 1 matches one hop after another.
    var routingWorkers = RoutingTuning.workers
    public func useRoutingWorkers(_ count: Int) { routingWorkers = max(1, count) }
    /// Road areas parsed ahead of the regional matching (`RoadGraphStore`).
    let roadGraphs = RoadGraphStore()
    /// How much of the stored road areas the routing steps keep at once (`RoadHolding`).
    var roadHolding = RoadHolding.standard
    /// Street distances measured while the check behind opening ran, by trip: saved after it (`keepHeldStreetDistances`).
    var heldStreetDistances: [UUID: RecallStreetDistances] = [:]
    func useRoadHolding(_ holding: RoadHolding) { roadHolding = holding; roadGraphs.hold(holding) }
    /// The photos' visual features as last read from their cache file (`PhotoSamePlace`).
    nonisolated let keptFeatures = SharedPhotoFeatureStore.Kept()
    /// Whether what the photos show (their kept visual features and the local model's same-place
    /// answers) may keep a stay whole: only while 사진 장면 읽기 is on. Off, stays follow position alone.
    var usesPhotoContent: @Sendable () -> Bool = { LocalAIFeature.sceneReading.isOn() }
    public func usePhotoContent(when allowed: @escaping @Sendable () -> Bool) { usesPhotoContent = allowed }
    /// Whether this session's regional matching parsed an area: only then are the next ones parsed ahead,
    /// so a rerun whose roads are all saved parses none.
    var parsesRoadsAhead = false
    /// Route-first matches the driver took from those worked out ahead (`RouteFirstRun.matchAhead`).
    var routeFirstMatchesTakenAhead = 0
    /// Tests only: the driver waits for a match queued ahead instead of working it out itself, so how
    /// many are taken does not depend on when the helper threads are scheduled.
    var routeFirstWaitsForQueuedAhead = false
    /// Movements whose route-first row was worked out ahead on several threads (`routeFirstSelections`).
    var routeFirstMovementsSelectedAhead = 0
    /// Movements whose slice a replay worked out on several threads (`replayRouteFirst`).
    var routeFirstReplayPiecesAhead = 0
    var excursionLineCache = ExcursionLineCache()
    /// Whether the library copies its database on its own (`ArchiveSnapshots`): before an automatic pass
    /// and once a day. Off by default; the copy made before deleting a trip or removing a folder is made
    /// either way.
    var keepsAutomaticCopies = false
    var roadCoverageMemo: RoadCoverageMemo?
    public func useRoadCoverageCache(at directory: URL) { roadCoverageMemo = RoadCoverageMemo(directory: directory) }
    /// The zones whose boundaries contain a place (the app's offline polygon index), or nil when the
    /// boundaries cannot be read. Without them the nearest city of the system's zone table stands in,
    /// which can be across a zone border.
    var placeTimeZones: (@Sendable (GeoCoordinate) -> [String]?)?
    public func usePlaceTimeZones(_ lookup: @escaping @Sendable (GeoCoordinate) -> [String]?) { placeTimeZones = lookup }
    /// The app's bundled airport catalog, read when first needed; nil when it cannot be read. With it a
    /// short flight between two airports is a flight, and a flight is drawn from and to its airports.
    var bundledAirports: (@Sendable () -> AirportCatalog?)?
    public func useAirports(_ catalog: @escaping @Sendable () -> AirportCatalog?) { bundledAirports = catalog; flightAirportsCache = nil }
    /// One trip's airports (`flightAirports(tripID:)`), for the bundled catalog and offline aerodromes they came from.
    var flightAirportsCache: (tripID: UUID, key: String, airports: FlightAirports)?
    var ferrySubsetCache: [RetainedRoadNetworkKey: FerrySourceSubset] = [:]
    var networkExtentCache: [RetainedRoadNetworkKey: NetworkCoverageExtent] = [:]
    var roadSubsetExtentCache: [RetainedRoadNetworkKey: NetworkCoverageExtent?] = [:]
    var restrictedRoadWayCache: [RetainedRoadNetworkKey: (access: [RoadMode: Set<Int64>], walkingRings: Set<Int64>)] = [:]
    /// Where each area's access summary is kept between launches, so a saved road draws without reading the area.
    var roadAccessDirectory: URL? = RoadAccessDiskCache.directory
    func useRoadAccessCache(at directory: URL?) { roadAccessDirectory = directory }
    var networkSnapCache: (key: RetainedRoadNetworkKey, indices: [RoadMode: NetworkSnapper.Index])?
    /// The graphs of the areas long hops were last matched over joined (`joinedRoadSnapIndex`), and the
    /// last few joined networks with their snap indexes, oldest first.
    var joinedRoadAreas = RouteFirstNetworks.joinedAreas()
    var joinedRoadCache: [(key: String, network: RoadNetwork, indices: [RoadMode: NetworkSnapper.Index])] = []
    /// Areas whose own bytes could not be read or parsed: no long hop is joined over them until the trip's
    /// caches are let go of (`releaseOpenTripCaches`) or the area is forgotten.
    var unjoinableAreas = Set<UUID>()
    /// The route-first matching of one trip while it is under way (`beginRouteFirstRoads`): its journeys
    /// and the road graphs they share, kept between the short steps the app takes it in.
    var routeFirstRun: RouteFirstRun?
    var transitCache: (id: UUID, feed: GTFSFeed)?
    private let libraryAccess: ScopedAccess
    /// FirstScreen.token: a mark that goes away before the first write that changes what a screen shows (`LibraryContentToken`).
    public nonisolated let contentToken: LibraryContentToken

    private init(url: URL, manifest: LibraryManifest, access: ScopedAccess, database: Database) {
        self.url = url
        self.manifest = manifest
        self.libraryAccess = access
        self.database = database
        self.migrationBackupURL = database.migrationBackupURL
        let token = LibraryContentToken(folder: url)
        contentToken = token
        database.onContentWrite = { token.contentWillChange() }
    }

    public static func create(at url: URL, title: String) throws -> LibrarySession {
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw LibraryError.invalidLibrary(String(localized: "새 폴더 이름을 선택하세요. 기존 폴더는 덮어쓰지 않습니다."))
        }
        let access = ScopedAccess(url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        do {
            let manifest = LibraryManifest(title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Travel Archive" : title)
            try FileManager.default.createDirectory(at: url.appendingPathComponent("Thumbnails"), withIntermediateDirectories: false)
            try ReplaceableFile.write(JSONEncoder().encode(manifest), to: url.appendingPathComponent("Library.json"))
            let database = try Database(url: url.appendingPathComponent("Archive.sqlite"), create: true)
            return LibrarySession(url: url, manifest: manifest, access: access, database: database)
        } catch {
            // Only remove the new directory this call exclusively created.
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    public static func open(at url: URL) throws -> LibrarySession {
        try open(at: url, checkingBehind: false)
    }

    /// `open(at:)` followed by `snapshot()`, with SQLite's integrity check of the database run beside
    /// the snapshot's reads instead of before them (`Database(checkingBehind:)`). Neither is handed on
    /// before the check found the library intact; otherwise this throws what `open(at:)` throws, whatever
    /// the reads returned or threw meanwhile. A write waits for the check, and none is made on a damaged library.
    public static func openWithSnapshot(at url: URL, light: Bool = false) async throws -> (session: LibrarySession, snapshot: LibrarySnapshot) {
        let session = try open(at: url, checkingBehind: true)
        if light { await session.useLightSnapshots() }
        let snapshot = try await session.snapshotConfirmingCheck()
        await session.raiseDeferredFormat()
        return (session, snapshot)
    }

    /// `openWithSnapshot(at:)` without waiting for the integrity check: the snapshot is handed on at once and `check` blocks its
    /// caller until the check has finished (true: intact; nil: none ran). Writes still wait for the check inside the session, and
    /// the caller closes the library when it says false.
    /// Called once the check behind a deferred opening found the library intact: writes the format mark opening left out.
    public func raiseDeferredFormat() {
        guard database.formatMarkDeferred else { return }
        try? database.raiseFormatIfAlreadyUsed()
    }

    /// Snapshots leave out the trips' analyses (`TripSnapshot.analyses`, which no screen reads: each analysis is read where it is
    /// used). A big library holds many large ones: 5 s of reading on Windows for 85. Off by default; the headless core turns it on.
    private(set) var lightSnapshots = false
    public func useLightSnapshots(_ on: Bool = true) { lightSnapshots = on }

    func deferredCheck() -> (@Sendable () -> Bool)? { database.deferredCheckWaiter() }
    /// Starts the check a held opening (`holdCheck`) is waiting to run: the first screen is up.
    public func releaseCheck() { database.releaseCheck() }

    public static func openWithSnapshotUnconfirmed(at url: URL, light: Bool = false, holdCheck: Bool = false, deferFolderLooks: Bool = false) async throws -> (session: LibrarySession, snapshot: LibrarySnapshot, check: (@Sendable () -> Bool)?) {
        let session = try open(at: url, checkingBehind: true, holdCheck: holdCheck)
        if light { await session.useLightSnapshots() }
        let check = await session.deferredCheck()
        return (session, try await session.snapshot(deferFolderLooks: deferFolderLooks), check)
    }

    /// `open(at:)` with SQLite's integrity check of the database run on its own connection beside the
    /// session's work instead of before it (`Database(checkingBehind:)`). Writes wait for the check, and none
    /// is made on a damaged library; anything read meanwhile is handed on only after `confirmIntact()`.
    public static func openCheckingBehind(at url: URL) throws -> LibrarySession {
        try open(at: url, checkingBehind: true)
    }

    /// Opens a library over an OS-enforced read-only connection: nothing is created, migrated or written,
    /// and any write throws. For tools that only read a library in use.
    public static func openReadingOnly(at url: URL) throws -> LibrarySession {
        let access = ScopedAccess(url)
        let manifest = try JSONDecoder().decode(LibraryManifest.self, from: Data(contentsOf: url.appendingPathComponent("Library.json")))
        guard manifest.formatVersion == 1 else { throw LibraryError.invalidLibrary(String(localized: "이 앱에서 지원하지 않는 보관함 형식(\(String(describing: manifest.formatVersion)))입니다.")) }
        let database = try Database(url: url.appendingPathComponent("Archive.sqlite"), create: false, readOnly: true, checkingBehind: true)
        return LibrarySession(url: url, manifest: manifest, access: access, database: database)
    }

    /// Waits for the integrity check of a session opened with `openCheckingBehind(at:)` and throws what
    /// `open(at:)` would have thrown if it found the library damaged. Returns at once once it has passed.
    public func confirmIntact() throws { try database.confirmIntact() }

    private static func open(at url: URL, checkingBehind: Bool, holdCheck: Bool = false) throws -> LibrarySession {
        let access = ScopedAccess(url)
        let manifest: LibraryManifest
        do { manifest = try JSONDecoder().decode(LibraryManifest.self, from: Data(contentsOf: url.appendingPathComponent("Library.json"))) }
        catch { throw LibraryError.invalidLibrary(String(localized: "Library.json과 Archive.sqlite가 있는 Trailback 보관함 폴더를 선택하세요. 파일이 손상되었거나 없다면 보관함 백업본을 열어주세요.")) }
        guard manifest.formatVersion == 1 else { throw LibraryError.invalidLibrary(String(localized: "이 앱에서 지원하지 않는 보관함 형식(\(String(describing: manifest.formatVersion)))입니다. 호환되는 Trailback 버전으로 열어주세요.")) }
        let database = try Database(url: url.appendingPathComponent("Archive.sqlite"), create: false, checkingBehind: checkingBehind, holdCheck: holdCheck)
        return LibrarySession(url: url, manifest: manifest, access: access, database: database)
    }

    /// The first snapshot of a session opened with the check behind: returned only once it passed.
    private func snapshotConfirmingCheck() throws -> LibrarySnapshot {
        let snapshot: LibrarySnapshot
        do { snapshot = try self.snapshot() } catch { try database.confirmIntact(); throw error }
        try database.confirmIntact()
        return snapshot
    }

    /// A separate, OS-enforced read-only SQLite connection for long map searches.
    /// Opening this reader never creates a database or migrates a library.
    public func roadComparisonReader() throws -> TripRoadComparisonReader {
        let access = ScopedAccess(url)
        let diskManifest = try JSONDecoder().decode(LibraryManifest.self, from: Data(contentsOf: url.appendingPathComponent("Library.json")))
        guard diskManifest.id == manifest.id, diskManifest.formatVersion == manifest.formatVersion else {
            throw LibraryError.invalidLibrary(String(localized: "보관함이 바뀌었습니다. 현재 여행을 다시 여세요."))
        }
        // Its integrity check runs beside the reader's preparation and matching, and is confirmed in
        // `verify` before anything it compared is shown, instead of holding this session while it runs.
        let db = try Database(url: url.appendingPathComponent("Archive.sqlite"), create: false, readOnly: true, checkingBehind: true)
        return TripRoadComparisonReader(session: LibrarySession(url: url, manifest: manifest, access: access, database: db))
    }

    public func snapshot(deferFolderLooks: Bool = false) throws -> LibrarySnapshot {
        // TRAILBACK_SNAPSHOT_TRACE=1 writes where the time went (ms): photos, folders and their fingerprints, trips, the content index.
        let tracing = ProcessInfo.processInfo.environment["TRAILBACK_SNAPSHOT_TRACE"] != nil
        var marks: [(String, Date)] = [("start", Date())]
        func mark(_ name: String) { if tracing { marks.append((name, Date())) } }
        let photos = try database.photos()
        mark("photos")
        // The raw/rendered pairs and content duplicates need the photos alone, so they are worked out on a
        // helper thread beside the folder checks and the reads below (width 1: here, first, as before).
        let relationships = ParallelWork.started(width: routingWorkers) { PhotoRelationships(photos: photos) }
        let photosBySource = Dictionary(grouping: photos, by: \.sourceID)
        var statuses: [SourceStatus] = []
        var missing = Set<UUID>()
        let sources = try database.sources()
        // Photos of a folder whose record could not be read cannot be found on disk.
        let readable = Set(sources.map(\.id))
        missing.formUnion(photos.filter { !readable.contains($0.sourceID) }.map(\.id))
        // Where each folder is is settled here (it may renew a bookmark in the library); looking at every original
        // on the drive is only file-system calls, so it goes on a helper thread beside the reads below and is joined
        // before anything uses it. A slow drive no longer holds the library reads, and they no longer hold it.
        struct FolderLook { let sourceID: UUID; let photos: [PhotoRecord]; let root: URL; let lease: ScopedAccess? }
        var looks: [FolderLook] = []
        for (source, lease) in zip(sources, try resolveAll(sources)) {
            let root = lease?.url ?? URL(fileURLWithPath: source.originalPath)
            statuses.append(SourceStatus(record: source, resolvedPath: root.path, isAvailable: lease != nil))
            let sourcePhotos = photosBySource[source.id] ?? []
            guard lease != nil else { missing.formUnion(sourcePhotos.map(\.id)); continue }
            looks.append(FolderLook(sourceID: source.id, photos: sourcePhotos, root: root, lease: lease))
        }
        mark("resolve")
        let folders = looks
        let lookAt: @Sendable (FolderLook) -> [FileFingerprint?] = { look in
            let found = Self.currentFingerprints(of: look.photos, under: look.root)
            withExtendedLifetime(look.lease) {}
            return found
        }
        // Each folder is looked at on its own, side by side: one listing from the drive each, nothing shared between them. Each is a part
        // of the answer that can be waited for alone.
        let calibrating: ParallelWork.Started<[FileFingerprint?]>?
        let leadIndex: Int?
        #if os(Windows) && canImport(CVolumeID)
        // The date conversion is checked against Foundation's on the first files read one at a time (`FastFingerprint`), and every folder
        // that starts before it is settled does that itself: six folders side by side read 144 files that way instead of 24. The first
        // folder big enough to be listed goes first; the others begin when it has.
        leadIndex = folders.firstIndex(where: { $0.photos.count >= 64 })
        if let lead = leadIndex, FastFingerprint.calibrated() == nil, !FastFingerprint.isOff {
            calibrating = ParallelWork.started(width: routingWorkers) { lookAt(folders[lead]) }
        } else { calibrating = nil }
        #else
        leadIndex = nil; calibrating = nil
        #endif
        let starts: [ParallelWork.Started<[FileFingerprint?]>] = folders.enumerated().map { index, look in
            if index == leadIndex, let calibrating { return calibrating }
            return ParallelWork.started(width: routingWorkers) {
                if let calibrating { _ = calibrating.join() }
                return lookAt(look)
            }
        }
        let parts: [FolderPart] = zip(folders, starts).map { look, started in
            FolderPart(sourceID: look.sourceID, answer: Late(later: {
                var missing = Set<UUID>(), changed = Set<UUID>()
                for (photo, current) in zip(look.photos, started.join()) {
                    guard let current else { missing.insert(photo.id); continue }
                    if current != photo.fingerprint { changed.insert(photo.id) }
                }
                return FolderAnswer(missing: missing, changed: changed)
            }))
        }
        let temporal = try temporalSnapshot(), trips = try tripSnapshot(history: !lightSnapshots)
        mark("temporal+trips")
        let subjects = try PhotoSubject.active(database.entities("photoSubject", as: PhotoSubject.self), photos: photos)
        mark("subjects")
        // The folders' answer is folded into the missing/changed sets once it is in. With `deferFolderLooks` (and no written photo
        // descriptions, whose check needs the changed set at once) it is folded in on the first ask instead, so the reads that follow
        // this snapshot go on beside the drive.
        let settle = { @Sendable (missing: Set<UUID>) -> FolderAnswer in
            var missing = missing, changed = Set<UUID>()
            for part in parts { let answer = part.answer.value; missing.formUnion(answer.missing); changed.formUnion(answer.changed) }
            return FolderAnswer(missing: missing, changed: changed)
        }
        let readsDescriptions = try deferFolderLooks ? !database.rows("SELECT payload FROM entities WHERE kind=? LIMIT 1", [.text("aiPhotoReview")]).isEmpty : true
        let folderLooks: FolderLooks, contentIndex: PhotoContentIndex
        if deferFolderLooks && !readsDescriptions {
            let started = missing, traced = tracing
            folderLooks = FolderLooks(later: {
                let from = Date()
                let answer = settle(started)
                if traced { FileHandle.standardError.write(Data("snapshot folder looks: waited \(Int(Date().timeIntervalSince(from) * 1000)) ms when first asked\n".utf8)) }
                return answer
            })
            contentIndex = .empty
            mark("fingerprints (later)")
        } else {
            let answer = settle(missing)
            folderLooks = FolderLooks(answer)
            mark("fingerprints")
            contentIndex = try readPhotoContentIndex(photos: photos, changedPhotoIDs: answer.changed)
            mark("content index")
        }
        let joined: Late<PhotoRelationships> = deferFolderLooks ? Late(later: { relationships.join() }) : Late(relationships.join())
        mark("relationships")
        if tracing {
            let line = zip(marks, marks.dropFirst()).map { "\($1.0) \(Int($1.1.timeIntervalSince($0.1) * 1000))" }.joined(separator: " ")
            FileHandle.standardError.write(Data("snapshot trace (\(photos.count) photos, ms): \(line)\n".utf8))
        }
        return LibrarySnapshot(manifest: manifest, photos: photos, sources: statuses, looks: folderLooks, temporal: temporal, trips: trips, relationships: joined,
            subjectsByPhoto: subjects, photoContentIndex: contentIndex,
            unreadableRecordCount: database.unreadableRowCount, parts: deferFolderLooks && !readsDescriptions ? parts : [])
    }

    /// The light check for coming back to the app: whether each photo folder is connected, and
    /// nothing else. Returns nil while every folder is as `snapshot` has it. A folder that went
    /// away takes its photos with it; one that came back has only its own originals looked for.
    /// Which originals changed is left as `snapshot` has it.
    public func refreshingConnections(of snapshot: LibrarySnapshot) throws -> LibrarySnapshot? {
        let known = Dictionary(snapshot.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var statuses: [SourceStatus] = []
        var missing = snapshot.unavailablePhotoIDs
        var differs = false
        let sources = try database.sources()
        for (source, lease) in zip(sources, try resolveAll(sources)) {
            let root = lease?.url ?? URL(fileURLWithPath: source.originalPath)
            let status = SourceStatus(record: source, resolvedPath: root.path, isAvailable: lease != nil)
            statuses.append(status)
            let before = known[source.id]
            if before?.resolvedPath != status.resolvedPath { differs = true }
            guard before?.isAvailable != status.isAvailable else { continue }
            differs = true
            let sourcePhotos = snapshot.photos.filter { $0.sourceID == source.id }
            guard lease != nil else { missing.formUnion(sourcePhotos.map(\.id)); continue }
            for (photo, current) in zip(sourcePhotos, Self.currentFingerprints(of: sourcePhotos, under: root)) {
                if current != nil { missing.remove(photo.id) } else { missing.insert(photo.id) }
            }
            withExtendedLifetime(lease) {}
        }
        guard differs || statuses.count != snapshot.sources.count else { return nil }
        return LibrarySnapshot(manifest: snapshot.manifest, photos: snapshot.photos, sources: statuses, unavailablePhotoIDs: missing,
            changedPhotoIDs: snapshot.changedPhotoIDs, temporal: snapshot.temporal, trips: snapshot.trips, relationships: snapshot.relationships,
            subjectsByPhoto: snapshot.subjectsByPhoto, photoContentIndex: snapshot.photoContentIndex, unreadableRecordCount: snapshot.unreadableRecordCount)
    }

    /// `currentFingerprint` of each photo, in the order of `photos`. Each is a few file-system calls and
    /// a folder can hold thousands of originals, so a large folder is looked at in parts on every core;
    /// the answers come back in order and are what looking at one photo at a time gives. The caller
    /// holds the folder's lease until this returns.
    private static func currentFingerprints(of photos: [PhotoRecord], under root: URL) -> [FileFingerprint?] {
        #if os(Windows) && canImport(CVolumeID)
        // A folder's photos from one listing of the folder each, once the date conversion has been checked against Foundation's
        // on the first files (`FastFingerprint`); until then, and for anything the listing does not answer, one at a time.
        if photos.count >= 64 {
            var head: [FileFingerprint?] = []
            if FastFingerprint.calibrated() == nil, !FastFingerprint.isOff {
                head = photos.prefix(24).map { currentFingerprint(of: $0, under: root) }
                if ProcessInfo.processInfo.environment["TRAILBACK_SNAPSHOT_TRACE"] != nil {
                    FileHandle.standardError.write(Data("fingerprints calibration: \(head.count) files read one at a time\n".utf8))
                }
            }
            if let convert = FastFingerprint.calibrated() {
                let rest = Array(photos.dropFirst(head.count))
                let byPath = Dictionary(rest.map { ($0.relativePath, $0) }, uniquingKeysWith: { first, _ in first })
                let tail = BatchFingerprint.fingerprints(of: rest.map(\.relativePath), resolve: { try? SafePath.resolve($0, under: root) },
                    single: { path in byPath[path].flatMap { currentFingerprint(of: $0, under: root) } }, convert: convert, lister: BatchFingerprint.windowsLister)
                return head + tail
            }
        }
        #endif
        let oneByOne = { photos.map { currentFingerprint(of: $0, under: root) } }
        let parts = Database.decodingParts(photos.count, perPart: 64)
        guard parts.count > 1 else { return oneByOne() }
        // Nothing here throws and the caller's cancellation is not looked at, so the map always finishes.
        let inParts = { (try? ParallelWork.orderedMap(parts, observesTask: false, { range in
            photos[range].map { currentFingerprint(of: $0, under: root) }
        })).map { Array($0.joined()) } }
        guard let fingerprints = inParts() else { return oneByOne() }
        if RoutingTuning.verifies, fingerprints != oneByOne() {
            // The folder may have changed between the two looks; only a difference that stays while the
            // folder holds still (two serial looks agreeing) is a fault of looking in parts.
            let serial = oneByOne()
            if let again = inParts(), serial == oneByOne() {
                precondition(again == serial, "originals looked at in parts differ from one at a time")
            }
        }
        return fingerprints
    }

    /// The original's fingerprint as it is on disk now, or nil when the file cannot be read.
    private static func currentFingerprint(of photo: PhotoRecord, under root: URL) -> FileFingerprint? {
        guard let original = try? SafePath.resolve(photo.relativePath, under: root),
              WindowsFileGuard.isReadableFile(original) else { return nil }
        return try? FileFingerprint.read(original)
    }

    /// A preview is one immutable file. Reading it must not wait behind route
    /// analysis or imports queued on the library actor.
    public nonisolated func thumbnailData(for id: UUID) -> Data? {
        try? Data(contentsOf: thumbnailURL(id), options: .mappedIfSafe)
    }

    public func originalURL(for id: UUID) throws -> URL {
        guard let photo = try database.photo(id: id),
              let source = try database.sources().first(where: { $0.id == photo.sourceID }),
              let access = try resolve(source) else { throw LibraryError.unavailable(String(localized: "원본 사진")) }
        defer { withExtendedLifetime(access) {} }
        let original = try SafePath.resolve(photo.relativePath, under: access.url)
        guard WindowsFileGuard.isReadableFile(original) else { throw LibraryError.unavailable(original.path) }
        return original
    }

    public func backup(to destination: URL) throws {
        let target = destination.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(destination.lastPathComponent).standardizedFileURL
        let base = url.standardizedFileURL.resolvingSymlinksInPath()
        guard !SafePath.isSameOrInside(target, of: base) else {
            throw LibraryError.invalidLibrary(String(localized: "현재 보관함 폴더 밖에 새 백업 위치를 선택하세요."))
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw LibraryError.invalidLibrary(String(localized: "백업 위치에 이미 파일이나 폴더가 있습니다. 덮어쓰지 않도록 새 이름을 선택하세요.")) }
        let access = ScopedAccess(destination)
        defer { withExtendedLifetime(access) {} }
        // The copy is made under a hidden name and takes the chosen name only once it is whole, so a backup
        // cut off by a quit or a crash never leaves something that looks like a library.
        let partial = Self.partialBackupURL(for: destination)
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: false)
        do {
            try database.backup(to: partial.appendingPathComponent("Archive.sqlite"))
            // The roads already fetched come along, so the copy shows the same routes without fetching them again.
            try database.backupRoadCache(to: partial.appendingPathComponent(Database.roadCacheName))
            try FileManager.default.copyItem(at: url.appendingPathComponent("Library.json"), to: partial.appendingPathComponent("Library.json"))
            // Files pasted into journal memos exist only here; a backup without them loses the memo's images.
            // Entry by entry, so a backup of many previews can be stopped; a stopped backup is removed below.
            for folder in ["Thumbnails", "Attachments", "ReceivedPhotos"] where FileManager.default.fileExists(atPath: url.appendingPathComponent(folder).path) {
                let copy = partial.appendingPathComponent(folder)
                try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
                for name in try FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(folder).path) {
                    try Task.checkCancellation()
                    try FileManager.default.copyItem(at: url.appendingPathComponent(folder).appendingPathComponent(name), to: copy.appendingPathComponent(name))
                }
            }
            try Task.checkCancellation()
            // A rename in the same folder: it never replaces something that appeared at the chosen name meanwhile.
            try FileManager.default.moveItem(at: partial, to: destination)
        } catch { try? FileManager.default.removeItem(at: partial); throw error }
    }

    /// The hidden sibling a backup is written to before it takes its name: ".<name>.partial", or a numbered
    /// one when a copy cut off earlier still holds that name, so nothing already on disk is touched.
    static func partialBackupURL(for destination: URL) -> URL {
        let folder = destination.deletingLastPathComponent()
        let name = destination.lastPathComponent
        var candidate = folder.appendingPathComponent(".\(name).partial")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(".\(name).\(number).partial"); number += 1
        }
        return candidate
    }

    nonisolated func thumbnailURL(_ id: UUID) -> URL { url.appendingPathComponent("Thumbnails/\(id.uuidString).jpg", isDirectory: false) }

    func resolve(_ source: SourceRecord) throws -> ScopedAccess? {
        guard let found = Self.locate(source, libraryURL: url) else { return nil }
        if let renewed = found.renewedBookmark {
            var updated = source
            updated.bookmark = renewed
            try database.save(updated)
        }
        return found.access
    }

    /// `resolve` of each source, in order. Finding a folder asks the file system (and a drive that is slow
    /// to answer) a few times, so the folders are found on every core first; the renewed bookmarks are
    /// then saved here, in the order of `sources`, and the first save that fails throws as it did.
    /// `width` 1 resolves one source at a time.
    func resolveAll(_ sources: [SourceRecord], width: Int = RoutingTuning.workers) throws -> [ScopedAccess?] {
        guard width > 1, sources.count > 1 else { return try sources.map { try resolve($0) } }
        let libraryURL = url
        let locate = { try? ParallelWork.orderedMap(sources, width: width, observesTask: false) { Self.locate($0, libraryURL: libraryURL) } }
        guard let found = locate() else { return try sources.map { try resolve($0) } }
        ParallelWork.checkFileLooks(found, "photo folders found on every core differ from one at a time",
            same: { a, b in a.count == b.count && zip(a, b).allSatisfy { $0?.access.url == $1?.access.url && ($0?.renewedBookmark == nil) == ($1?.renewedBookmark == nil) } },
            serial: { sources.map { Self.locate($0, libraryURL: libraryURL) } }, parallel: locate)
        return try zip(sources, found).map { source, found in
            guard let found else { return nil }
            if let renewed = found.renewedBookmark {
                var updated = source
                updated.bookmark = renewed
                try database.save(updated)
            }
            return found.access
        }
    }

    /// The folder a source names, by its bookmark, its place inside the library, then its first path. Only
    /// file-system reads, so it can run off this actor; a stale bookmark comes back renewed for the caller to save.
    nonisolated static func locate(_ source: SourceRecord, libraryURL: URL) -> (access: ScopedAccess, renewedBookmark: Data?)? {
        var candidates: [URL] = []
        var stale = false
        if let resolved = try? ScopedAccess.resolve(source.bookmark) {
            candidates.append(resolved.url)
            stale = resolved.stale
        }
        if let relative = source.libraryRelativePath {
            candidates.append(libraryURL.appendingPathComponent(relative).standardizedFileURL)
        }
        candidates.append(URL(fileURLWithPath: source.originalPath))
        #if canImport(Darwin)
        let checksVolume = source.volumeID != nil
        #else
        // A library made on a Mac: its paths are the Mac's, and its drive ids no other system reads.
        candidates += ForeignSourcePaths.candidates(for: source.originalPath, home: FileManager.default.homeDirectoryForCurrentUser,
                                                    roots: ForeignSourcePaths.mountRoots)
        let checksVolume = false
        #endif
        for candidate in candidates {
            let access = ScopedAccess(candidate)
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &directory), directory.boolValue,
                  FileManager.default.isReadableFile(atPath: candidate.path),
                  !checksVolume || ScopedAccess.volumeID(candidate) == source.volumeID else { continue }
            return (access, stale ? try? ScopedAccess.bookmark(candidate, readOnly: true) : nil)
        }
        return nil
    }
}
