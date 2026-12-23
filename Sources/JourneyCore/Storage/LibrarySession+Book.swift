import Foundation

extension LibrarySession {
    /// The trip's saved day records, plus an unsaved draft for every trip day in `days` that has photos
    /// but no saved record. A draft groups the day's photos the way the itinerary does (in time order,
    /// split into the same photo groups), so a day the owner only looked at is still in the book.
    /// Drafts are never written; their IDs are stable so a book composition can keep choosing them.
    /// `printing`: the chapters chosen for print, when known. A record left out of the book then keeps
    /// none of its photos from the drafts of the days it spans.
    public func bookJournals(tripID: UUID, days: [TripRecallDay], printing: Set<UUID>? = nil) throws -> JournalSnapshot {
        try database.execute("BEGIN DEFERRED")
        do { let result = try readBookJournals(tripID: tripID, days: days, printing: printing); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }

    // Caller owns the transaction.
    func readBookJournals(tripID: UUID, days: [TripRecallDay], printing: Set<UUID>? = nil) throws -> JournalSnapshot {
        let saved = try readJournals()
        let recorded = Set(saved.days.filter { $0.tripID == tripID }.map(\.day))
        let missing = days.filter { !recorded.contains($0.id) }
        guard !missing.isEmpty, try (currentTrip(id: tripID) != nil) else { return saved }
        let workspace = try tripWorkspace(tripID: tripID)
        let trip = workspace.revision.trip
        let landmarks = try? recallLandmarkVisits(tripID: tripID)
        let contexts = (try? RecallPhotoEpisodeContext.sources(in: workspace, reviews: tripReviews(), landmarks: landmarks)) ?? []
        let areaNames = (try? offlinePlaceNames()) ?? [:]
        // A record kept under an earlier day rule can span several of today's days: its photos stay in
        // that record's chapter and are not repeated in a draft of a day it covers.
        let recordedPhotos = Set(saved.days.filter { $0.tripID == tripID && printing?.contains($0.id) != false }
            .flatMap { saved.revision(for: $0.id)?.photoIDs ?? [] })
        var draftDays: [JournalDay] = [], drafts: [JournalRevision] = []
        for day in missing {
            let scope: JournalTravelDayScope?, zoneID: String
            if day.id.hasPrefix("travel:") {
                guard let zone = day.localTimeZoneID, TimeZone(identifier: zone) != nil, let localDate = day.civilDay else { continue }
                scope = JournalTravelDayScope(interval: day.interval, localDate: localDate, initialTimeZoneID: zone, transitions: day.transitions)
                zoneID = zone
            } else { scope = nil; zoneID = trip.timeZoneID }
            guard var sources = try? journalSources(workspace: workspace, day: day.id, zoneID: zoneID, travelScope: scope) else { continue }
            if !recordedPhotos.isEmpty { sources = sources.leaving(recordedPhotos) }
            guard !sources.photos.isEmpty else { continue }
            let cells = try bookDraftCells(sources.photos, day: day, tripZoneID: trip.timeZoneID, contexts: contexts, areaNames: areaNames, landmarks: landmarks)
            let id = try JournalSnapshot.bookDraftJournalID(tripID: tripID, day: day.id)
            draftDays.append(JournalDay(id: id, tripID: tripID, day: day.id, timeZoneID: zoneID, createdAt: day.interval.start, travelScope: scope))
            drafts.append(JournalRevision(id: try JournalNotebook.cellID(seed: "book-day-draft-v1:\(workspace.revision.id):\(day.id)"),
                journalID: id, title: String(localized: "\(String(describing: trip.title)) · \(String(describing: day.number))일차"), narrative: "", photoIDs: cells.flatMap(\.photoIDs),
                knowledgeIDs: [], visitIDs: [], routeIDs: nil, sources: sources, sourceSignature: nil, aiReferences: nil, cells: cells,
                origin: .starter, createdAt: day.interval.start, supersedesID: nil, restoredFromID: nil))
        }
        return JournalSnapshot(days: saved.days + draftDays, revisions: saved.revisions + drafts)
    }

    /// The itinerary's photo groups for one day, titled by a place the owner named, the area the place
    /// store named for the spot (`nameOfflinePlaces`) or their local time.
    private func bookDraftCells(_ photos: [TripPhotoMoment], day: TripRecallDay, tripZoneID: String,
                                contexts: [RecallPhotoEpisodeContext], areaNames: [String: OfflinePlaceNameSet.Entry] = [:],
                                landmarks: RecallLandmarkVisitSet? = nil) throws -> [JournalCell] {
        let episodes = (try? RecallPhotoEpisodes.groups(photos, timeZoneID: tripZoneID, contexts: contexts, days: [day])) ?? []
        // "HH:mm" in the day's zone at that moment, by hand from a calendar kept for each zone: setting a DateFormatter's zone for
        // every time rebuilt its ICU formatter each time (off the Mac that was most of a 20,000-photo book's first look).
        var calendars: [String: Calendar] = [:]
        func clock(_ date: Date?) -> String {
            guard let date else { return "" }
            let id = day.timeZoneID(at: date, fallback: tripZoneID)
            var calendar = calendars[id] ?? Calendar(identifier: .gregorian)
            if calendars[id] == nil { calendar.timeZone = TimeZone(identifier: id) ?? TimeZone(identifier: tripZoneID) ?? .current; calendars[id] = calendar }
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        var cells = episodes.map { episode -> JournalCell in
            let first = clock(episode.photos.first?.time), last = clock(episode.photos.last?.time)
            let area = episode.kind == .nearbyPhotos ? episode.photos.lazy.compactMap(\.coordinate).first.flatMap { OfflinePlaceNameSet.areaName(areaNames[OfflinePlaceNameSet.key($0)]) } : nil
            let landmark = episode.context?.basis == .landmarkVisit ? episode.context.map { ($0.languageTitle ?? $0.title) + RecallLandmarkVisit.inferredSuffix($0, in: landmarks) } : nil
            let title = episode.placeName ?? landmark ?? episode.context?.title ?? area ?? (first == last ? first : "\(first)–\(last)")
            let ids = episode.photos.map(\.id)
            return JournalCell(kind: .photoGroup, title: String(title.prefix(200)), photoIDs: ids, coverPhotoID: ids.first, origin: .sourceDraft)
        }
        // Every photo of the day stays in the book even if grouping could not place it.
        if Set(cells.flatMap(\.photoIDs)) != Set(photos.map(\.id)) || cells.flatMap(\.photoIDs).count != photos.count {
            let ids = photos.map(\.id)
            cells = [JournalCell(kind: .photoGroup, title: "사진", photoIDs: ids, coverPhotoID: ids.first, origin: .sourceDraft)]
        }
        return cells
    }

    /// - Parameter map: the trip map the app already shows. The book's maps draw its lines, so they
    ///   are the same lines and are not worked out a second time; without it (or when it belongs to
    ///   another state of the trip) the map is read here.
    public func prepareBook(tripID: UUID, journalIDs: [UUID], title: String, layout: BookLayout, includesMap: Bool, captions: [BookPhotoCaption] = [],
                            days: [TripRecallDay] = [], map: RecallMapWorkspace? = nil) throws -> BookSnapshot {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 1600, !journalIDs.isEmpty, journalIDs.count <= 180,
              Set(journalIDs).count == journalIDs.count else { throw BookExportError.invalid(String(localized: "제목을 입력하고 중복 없이 1~180개의 하루를 선택하세요.")) }
        let state = try bookJournals(tripID: tripID, days: days, printing: Set(journalIDs))
        try validateBookCaptions(captions, tripID: tripID, journals: state)
        let chapters = try journalIDs.map { id -> BookChapter in
            guard let day = state.days.first(where: { $0.id == id && $0.tripID == tripID }),
                  let revision = state.revision(for: id) else { throw BookExportError.invalid(String(localized: "이 여행의 하루만 내보낼 수 있습니다. 책을 닫았다 다시 여세요.")) }
            let currentPhotos = Set(revision.photoIDs)
            let descriptions = captions.filter { $0.journalID == id && currentPhotos.contains($0.photoID) }
            return BookChapter(day: day, revision: revision, captions: Dictionary(uniqueKeysWithValues: descriptions.map { ($0.photoID, $0.text) }))
        }
        try BookSnapshot.checkSize(layout: layout, chapters: chapters)
        guard includesMap else {
            return BookSnapshot(id: UUID(), title: title, layout: layout, includesMap: false, createdAt: Date(), chapters: chapters)
        }
        // The whole-trip map shows every day of the trip, in the trip's order, whichever days are printed.
        let tripDays = days.isEmpty ? chapters.map(\.day) : days.compactMap { recallDay in
            state.days.first { $0.tripID == tripID && $0.day == recallDay.id }
        }
        let whole = tripDays.compactMap { day in state.revision(for: day.id).map { BookChapter(day: day, revision: $0, captions: [:]) } }
        let recorded = bookRecordedDays(tripID: tripID, days: whole.map(\.day) + chapters.map(\.day), tripDays: days, shown: map)
        func placed(_ list: [BookChapter]) -> [BookChapter] {
            list.enumerated().map { index, chapter in
                var chapter = chapter
                chapter.recorded = recorded.days[chapter.day.id] ?? .init()
                chapter.dayNumber = recorded.numbers[chapter.day.day] ?? index + 1
                return chapter
            }
        }
        let mapped = placed(chapters)
        let id = UUID()
        // Each map is thinned to what a printed figure can show, so no trip is too long for its maps.
        return BookSnapshot(id: id, title: title, layout: layout, includesMap: true, createdAt: Date(), chapters: mapped,
            maps: BookSnapshot.plans(id: id, chapters: mapped, trip: whole.isEmpty ? nil : placed(whole)))
    }

    /// Each day's lines for its map, read the way the trip map reads them: the recorded track, the
    /// routes the map keeps (matched to roads or a railway on this Mac, or reviewed by the owner),
    /// the raw records between photos, and the hops the owner saved as a flight, train or ferry.
    /// A trip whose map cannot be read gets its maps from the recorded track, photos and the day's
    /// saved routes alone.
    private func bookRecordedDays(tripID: UUID, days: [JournalDay], tripDays: [TripRecallDay], shown: RecallMapWorkspace?)
        -> (days: [UUID: BookRouteFigure.Recorded], numbers: [String: Int]) {
        var presentation: (workspace: TripWorkspace, map: RecallMapWorkspace)?
        if let shown, let workspace = try? tripWorkspace(tripID: tripID),
           shown.tripRevisionID == workspace.revision.id, shown.analysisID == workspace.analysis?.id {
            presentation = (workspace, shown)
        } else if let read = try? recallPresentation(tripID: tripID, includeRoadCandidates: true) {
            presentation = (read.workspace, read.map)
        }
        guard let workspace = presentation?.workspace ?? (try? tripWorkspace(tripID: tripID)) else { return ([:], [:]) }
        let tripDays = tripDays.isEmpty ? ((try? TripRecallDay.days(for: workspace.revision.trip)) ?? []) : tripDays
        let numbers = Dictionary(tripDays.map { ($0.id, $0.number) }, uniquingKeysWith: { first, _ in first })
        let stale = workspace.isAnalysisStale
        let layers = presentation?.map.map.layers
            ?? ((try? RecallMapBuilder.build(trip: workspace.revision.trip, observations: workspace.observations, routes: []))?.layers ?? [])
        let traces = layers.filter { $0.kind == .sampleTrace && $0.geometry.count > 1 }
        // A route the owner drew is the one line for its time: a train ride under it is not drawn either.
        let ownerSpans = layers.filter { $0.ownerRouteID != nil }.map { DateInterval(start: $0.start, end: $0.end) }
        let rail = stale ? [] : ((try? recallRailLines(tripID: tripID)) ?? [])
            .filter { $0.analysisID == workspace.analysis?.id && $0.end > $0.start && $0.geometry.count > 1
                && !RecallOwnerRouteCoverage.covers(start: $0.start, end: $0.end, spans: ownerSpans) }
        // A train ride's railway is the one line for its time; a road guess for the same hop is not drawn.
        let routes = stale ? [] : layers.filter { layer in
            layer.kind != .sampleTrace && !layer.isUnreviewedFlightHop && !(layer.kind == .unreviewedHypothesis
                && rail.contains { $0.start <= layer.start.addingTimeInterval(60) && $0.end >= layer.end.addingTimeInterval(-60) })
        }
        let buses = stale ? [] : ((try? recallTransitLabels(tripID: tripID)) ?? []).filter { $0.analysisID == workspace.analysis?.id }
        let stored: [BookRouteFigure.Recorded.Stored] = routes.map { layer in
                var line = BookRouteFigure.Recorded.Stored.layer(layer)
                // A bus ride's line, as the itinerary names it.
                if layer.roadMode == .driving {
                    line.title = buses.first { $0.movementID == layer.movementID || $0.proposalID == layer.roadProposalID }?.label.text
                }
                return line
            }
            + rail.map { .init(start: $0.start, end: $0.end, parts: [$0.geometry], confirmed: false, attribution: BookRouteFigure.osmCredit, title: $0.line?.text) }
        let samples = workspace.observations.filter { $0.origin.isTrackEvidence }.sorted { $0.timestamp < $1.timestamp }
        var flights: [DateInterval] = [], unconfirmed: [DateInterval] = [], ground: [DateInterval] = []
        if let analysis = workspace.analysis, let reviews = try? tripReviews() {
            let latest = Dictionary(reviews.filter { $0.analysisID == analysis.id }.map { ($0.candidateID, $0) }, uniquingKeysWith: { _, newer in newer })
            for movement in analysis.movements where movement.end > movement.start && latest[movement.id]?.decision == .accepted {
                switch latest[movement.id]?.mode {
                case .flight: flights.append(DateInterval(start: movement.start, end: movement.end))
                case .rail, .ferry: unconfirmed.append(DateInterval(start: movement.start, end: movement.end))
                case .walking, .road, .cycling: ground.append(DateInterval(start: movement.start, end: movement.end))
                // A 기타 move (`RecallOtherMode`) is the owner's own, on the ground like these.
                case .unknown: if latest[movement.id].map(RecallOtherMode.isOther) == true { ground.append(DateInterval(start: movement.start, end: movement.end)) }
                default: break
                }
            }
        }
        func first(atOrAfter time: Date) -> Int {
            var low = 0, high = samples.count
            while low < high { let middle = (low + high) / 2; if samples[middle].timestamp < time { low = middle + 1 } else { high = middle } }
            return low
        }
        // The dots stand where the trip map stands the photos; a record the owner chose to keep stays.
        var adjustments = stale ? [:] : presentation?.map.photoPositionAdjustments ?? [:]
        if !adjustments.isEmpty, let trusted = try? trustedRecordedPhotoIDs(tripID: tripID) { adjustments = adjustments.filter { !trusted.contains($0.key) } }
        let airports = try? flightAirports(tripID: tripID)
        var result: [UUID: BookRouteFigure.Recorded] = [:]
        for day in days {
            guard let interval = day.travelScope?.interval ?? (try? CivilDay.interval(day.day, zoneID: day.timeZoneID)) else { continue }
            let lower = first(atOrAfter: interval.start), upper = first(atOrAfter: interval.end)
            func within(_ start: Date, _ end: Date) -> Bool { end == start ? interval.contains(start) && start < interval.end : start < interval.end && end > interval.start }
            result[day.id] = .init(
                traces: traces.filter { within($0.start, $0.end) }.compactMap { Self.bookTrace($0, in: interval) },
                stored: stored.filter { within($0.start, $0.end) },
                samples: samples[lower..<max(lower, upper)].map { .init(time: $0.timestamp, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters) },
                flights: flights.filter { $0.start < interval.end && $0.end > interval.start },
                unconfirmed: unconfirmed.filter { $0.start < interval.end && $0.end > interval.start },
                ground: ground.filter { $0.start < interval.end && $0.end > interval.start },
                // A day the owner says had no flight draws none either.
                infersFlights: !workspace.unusedModes(from: interval.start, to: interval.end).contains(.flight), airports: airports,
                adjustments: adjustments)
        }
        return (result, numbers)
    }

    /// A recorded track as one day draws it: that day's own records only, so a recording that runs
    /// on through the night does not put the next day's journey on this day's map.
    private static func bookTrace(_ layer: RecallMapLayer, in day: DateInterval) -> BookRouteFigure.Recorded.Trace? {
        guard let times = layer.pointTimes, times.count == layer.geometry.count else {
            return .init(start: layer.start, end: layer.end, geometry: layer.geometry)
        }
        let kept = times.indices.filter { times[$0] >= day.start && times[$0] < day.end }
        guard let first = kept.first, let last = kept.last, last > first else { return nil }
        return .init(start: times[first], end: times[last], geometry: Array(layer.geometry[first...last]))
    }

    /// `maps` are the map pictures made for the book (see `BookMapSnapshots`), by map ID. A map
    /// without a picture is printed as a schematic that says so; the export never fails for it.
    public func renderBook(_ book: BookSnapshot, fontDirectory: URL,
                           includesRetainedPreviews: Bool = false, maps: [UUID: BookMapBackground] = [:]) throws -> BookExportResult {
        try renderBook(book, fontDirectory: fontDirectory, includesRetainedPreviews: includesRetainedPreviews, maps: maps,
                       readAheadWidth: RoutingTuning.workers)
    }

    /// `readAheadWidth` 1 reads each original only when the renderer asks for it.
    func renderBook(_ book: BookSnapshot, fontDirectory: URL, includesRetainedPreviews: Bool, maps: [UUID: BookMapBackground],
                    readAheadWidth: Int) throws -> BookExportResult {
        try Task.checkCancellation()
        let photos = Dictionary(uniqueKeysWithValues: try database.photos().map { ($0.id, $0) })
        let sources = Dictionary(uniqueKeysWithValues: try database.sources().map { ($0.id, $0) })
        let renderer = try BookPDFRenderer(book: book, fontDirectory: fontDirectory,
            photoNames: photos.mapValues(\.filename), includesRetainedPreviews: includesRetainedPreviews, maps: maps,
            attachment: { [self] in journalAttachmentURL(for: $0) })
        // The originals the book will ask for next are read on helper threads while this one is printed.
        let ahead = BookOriginalsAhead(order: BookPDFRenderer.photoOrder(of: book), width: readAheadWidth, libraryURL: url) { id in
            guard let photo = photos[id], let source = sources[photo.sourceID] else { return nil }
            return (photo, source)
        }
        defer {
            ahead?.finish()
            #if !canImport(ImageIO)
            BookDecodedPhotos.clear()
            #endif
        }
        return try renderer.render { id in
            guard let photo = photos[id], let source = sources[photo.sourceID] else { throw BookExportError.unavailable }
            do {
                let (data, asset) = try loadBookOriginal(photo, source: source, ahead: ahead)
                return .init(data: data, originalAsset: asset)
            } catch BookExportError.unavailable where includesRetainedPreviews {
                guard let data = boundedRetainedPhotoPreview(id), validRetainedPhotoPreview(data, decode: true) else {
                    throw BookExportError.unavailable
                }
                return .init(data: data, originalAsset: nil)
            }
        }
    }

    private func loadBookOriginal(_ photo: PhotoRecord, source: SourceRecord, ahead: BookOriginalsAhead? = nil) throws -> (Data, BookPhotoAsset) {
        guard let access = try resolve(source) else { throw BookExportError.unavailable }
        defer { withExtendedLifetime(access) {} }
        // A read ahead is used only when it read this photo from the folder found here now.
        guard let early = ahead?.take(photo.id, root: access.url) else { return try Self.bookOriginal(photo, under: access.url) }
        ParallelWork.checkFileLooks(early, "book original read ahead differs from one read in turn",
            same: { ParallelWork.sameOutcome($0, $1) { $0.0 == $1.0 && Self.sameAsset($0.1, $1.1) } },
            serial: { Result { try Self.bookOriginal(photo, under: access.url) } },
            parallel: { ParallelWork.started(width: 2) { [root = access.url] in Result { try Self.bookOriginal(photo, under: root) } }.join() })
        return try early.get()
    }

    static func sameAsset(_ a: BookPhotoAsset, _ b: BookPhotoAsset) -> Bool {
        a.photoID == b.photoID && a.originalSHA256 == b.originalSHA256 && a.jpegSHA256 == b.jpegSHA256
            && a.width == b.width && a.height == b.height && a.matchedCatalogDigest == b.matchedCatalogDigest
    }

    /// The book's JPEG of one original under its folder's `root`: checked against the import, made at
    /// most 2,560 px, and checked again after. Only file reads and image work, so it runs off the session.
    /// `stop` nil looks at the task's cancellation where hashing does; a helper thread passes its own
    /// `stop`, asked between the steps and after every block hashed, and throws `CancellationError` once it says so.
    nonisolated static func bookOriginal(_ photo: PhotoRecord, under root: URL, stop: (() -> Bool)? = nil) throws -> (Data, BookPhotoAsset) {
        func checkStop() throws { if let stop, stop() { throw CancellationError() } }
        func sha256(_ url: URL) throws -> String {
            if let stop { return try FileDigest.sha256(of: url, stop: stop) }
            return try FileDigest.sha256(of: url)
        }
        let original = try SafePath.resolve(photo.relativePath, under: root)
        guard WindowsFileGuard.isReadableFile(original) else { throw BookExportError.unavailable }
        try checkStop()
        guard try FileFingerprint.read(original) == photo.fingerprint else { throw BookExportError.changed }
        guard photo.fingerprint.bytes <= 512 * 1024 * 1024 else { throw BookExportError.image }
        let digest = try sha256(original)
        guard photo.contentDigest == nil || photo.contentDigest == digest else { throw BookExportError.changed }
        try checkStop()
        // 2,560 px prints at about 300 dpi across an A4 page width, keeps a 16:9 photo above the
        // low-resolution warning, and keeps a trip book a sane size.
        guard let image = PhotoImageSource(url: original)?.thumbnail(maxPixelSize: 2560), image.width > 0, image.height > 0 else { throw BookExportError.image }
        try checkStop()
        guard let data = PlatformImageEncoding.jpeg(image, quality: 0.85), data.count <= 16 * 1024 * 1024 else { throw BookExportError.image }
        try checkStop()
        guard try FileFingerprint.read(original) == photo.fingerprint, try sha256(original) == digest else { throw BookExportError.changed }
        #if !canImport(ImageIO)
        BookDecodedPhotos.put(photo.id, image)
        #endif
        let asset = BookPhotoAsset(photoID: photo.id, originalSHA256: digest, jpegSHA256: AIContentDigest.sha256(data),
            width: image.width, height: image.height, matchedCatalogDigest: photo.contentDigest != nil)
        return (data, asset)
    }
}

/// The book's originals read ahead of the renderer, in the order it will ask for them: while one photo
/// is printed, the next `width` are found (`LibrarySession.locate`) and read on helper threads. The
/// session still resolves each photo's folder itself when the renderer asks, saving a renewed bookmark
/// as before, and uses a read ahead only when it was read under that same folder; otherwise it reads
/// in turn. The helpers never reach the library, hold at most `width` photos, and are waited for on
/// every way out; `finish` and a cancelled task stop them within a block of hashing. Used only on the session.
final class BookOriginalsAhead: @unchecked Sendable {
    typealias Read = (root: URL, outcome: Result<(Data, BookPhotoAsset), any Error>)?
    private let order: [UUID]
    private let width: Int
    private let lookup: (UUID) -> (PhotoRecord, SourceRecord)?
    private let libraryURL: URL
    /// Set when the reads under way are no longer wanted; asked by the helpers between steps and blocks.
    private let stopped = CancelFlag()
    private var started: [Int: ParallelWork.Started<Read>] = [:]
    /// The next place in `order` the renderer is expected to ask for, and the next one to start.
    private var asked = 0, nextStart = 0

    /// Nil when nothing would be read ahead: one core, or fewer than two photos.
    init?(order: [UUID], width: Int, libraryURL: URL, _ lookup: @escaping (UUID) -> (PhotoRecord, SourceRecord)?) {
        guard width > 1, order.count > 1 else { return nil }
        self.order = order; self.width = width; self.lookup = lookup; self.libraryURL = libraryURL
    }

    /// The read of `id` under `root`, or nil when it was not read ahead or was read under another folder.
    func take(_ id: UUID, root: URL) -> Result<(Data, BookPhotoAsset), any Error>? {
        // A cancelled task reads in turn, which throws where reading in turn would; the helpers stop.
        if Task.isCancelled { stopped.set(); return nil }
        guard let position = order[asked...].firstIndex(of: id) else { return nil }
        // Photos the renderer passed over are not wanted any more.
        for skipped in asked..<position { _ = started.removeValue(forKey: skipped)?.join() }
        asked = position + 1
        startUpTo(asked + width)
        guard let read = started.removeValue(forKey: position)?.join(), read.root == root else { return nil }
        return read.outcome
    }

    private func startUpTo(_ end: Int) {
        while nextStart < min(end, order.count) {
            defer { nextStart += 1 }
            guard let (photo, source) = lookup(order[nextStart]) else { continue }
            let libraryURL = libraryURL, stopped = stopped
            started[nextStart] = ParallelWork.started(width: width) { () -> Read in
                autoreleasepool {
                    guard !stopped.isSet, let found = LibrarySession.locate(source, libraryURL: libraryURL) else { return nil }
                    return withExtendedLifetime(found.access) {
                        (found.access.url, Result { try LibrarySession.bookOriginal(photo, under: found.access.url) { stopped.isSet } })
                    }
                }
            }
        }
    }

    /// Stops every read still under way, waits for it and lets it go.
    func finish() {
        stopped.set()
        for read in started.values { _ = read.join() }
        started.removeAll()
    }
}

extension JournalSnapshot {
    /// The stable ID of the unsaved book draft for one trip day (see `LibrarySession.bookJournals`).
    public static func bookDraftJournalID(tripID: UUID, day: String) throws -> UUID {
        try JournalNotebook.cellID(seed: "book-day-draft-v1:\(tripID):\(day)")
    }

    /// The book chapter that holds one trip day: its saved record, else its unsaved draft. Nil when
    /// the day has neither (no photos and no record), or belongs to another trip.
    public func bookJournalID(tripID: UUID, day: String) -> UUID? {
        days.first { $0.tripID == tripID && $0.day == day }?.id
    }

    /// A saved book composition read against the trip's current days. A day chosen while it was only
    /// a draft keeps its place, choice and photo captions once the owner writes a record for it; a
    /// caption whose day or photo is gone is dropped, so the composition always stays valid.
    public func bookCarryOver(_ composition: BookComposition, tripID: UUID)
        -> (ordered: [UUID], selected: Set<UUID>, captions: [BookPhotoCaption]) {
        let tripDays = days.filter { $0.tripID == tripID }
        let available = Set(tripDays.map(\.id))
        var replacement: [UUID: UUID] = [:]
        for day in tripDays {
            if let draft = try? Self.bookDraftJournalID(tripID: tripID, day: day.day), draft != day.id { replacement[draft] = day.id }
        }
        func current(_ id: UUID) -> UUID? { available.contains(id) ? id : replacement[id] }
        var seen = Set<UUID>(), ordered: [UUID] = []
        for id in composition.orderedJournalIDs.compactMap(current) where seen.insert(id).inserted { ordered.append(id) }
        let selected = Set(composition.selectedJournalIDs.compactMap(current))
        var photosByJournal: [UUID: Set<UUID>] = [:]
        for revision in revisions where available.contains(revision.journalID) {
            photosByJournal[revision.journalID, default: []].formUnion(revision.photoIDs)
        }
        // A caption written on the day's own ID wins over one carried from its old draft.
        let direct = composition.captions.filter { available.contains($0.journalID) }
        let carried = composition.captions.filter { !available.contains($0.journalID) }
        var keys = Set<String>(), captions: [BookPhotoCaption] = []
        for caption in direct + carried {
            guard let journal = current(caption.journalID), photosByJournal[journal]?.contains(caption.photoID) == true,
                  let moved = try? BookPhotoCaption(journalID: journal, photoID: caption.photoID, text: caption.text),
                  keys.insert(moved.id).inserted else { continue }
            captions.append(moved)
        }
        return (ordered, selected, captions)
    }
}

#if !canImport(ImageIO)
/// Off the Mac the book keeps each original's decoded 2,560 px picture until the renderer prints it, so the page image
/// is made from those pixels and not from a second decoding of the JPEG made from them. Holds at most the photos read ahead.
enum BookDecodedPhotos {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pictures: [UUID: RasterImage] = [:]
    static func put(_ id: UUID, _ image: RasterImage) { lock.lock(); pictures[id] = image; lock.unlock() }
    static func take(_ id: UUID) -> RasterImage? { lock.lock(); defer { lock.unlock() }; return pictures.removeValue(forKey: id) }
    static func clear() { lock.lock(); pictures.removeAll(); lock.unlock() }
}
#endif
