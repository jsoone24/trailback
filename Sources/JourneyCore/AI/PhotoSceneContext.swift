import Foundation

/// Where a photo was taken, asked with what the app computed around it. Asked plainly, the model
/// calls most cabin-like images "aircraft cabin in flight" even at walking speed in a street; the
/// app rules that out itself when GPS shows the traveller on foot or standing outside any airport
/// and flight, and offers the model only the settings left.
public enum PhotoSceneContext {
    public static let task = "scene.setting"
    /// 2: every scene is asked with context (time, sun, place, movement and the photos around it), not
    /// only the cabins the speeds rule out. A scene read under 1 (or before versions) stands until asked again.
    public static let version = 2
    public static let fields: PhotoContext.Fields = [.time, .sun, .position, .places, .route, .neighbours]
    static let cabin = "aircraft_cabin_in_flight"
    /// Scenes at an airport: the terminal and the aircraft at the gate.
    static let airport: Set<String> = ["airport", "aircraft_on_ground"]
    /// Scenes away from any airport or aircraft: on the way somewhere by land or water, or outdoors.
    static let away: Set<String> = ["train_or_station", "vehicle", "street", "nature", "water"]
    /// Where a photo can have been taken, as the scene question offers it.
    public static let settings = ["aircraft_cabin_in_flight", "aircraft_on_ground", "airport", "train_or_station", "vehicle", "street",
        "indoor", "nature", "water", "other"]

    static let labels: [String: String] = [
        "aircraft_cabin_in_flight": "inside an aircraft cabin, in flight",
        "aircraft_on_ground": "an aircraft on the ground, or its cabin before take-off or after landing",
        "airport": "an airport terminal or apron",
        "train_or_station": "inside a train, a platform or a railway station",
        "vehicle": "inside a car, bus or taxi",
        "street": "a street, square or town outdoors",
        "indoor": "indoors: a room, shop, restaurant, museum or hotel",
        "nature": "nature outdoors: mountains, fields, forest, beach",
        "water": "on or by water: a boat, river, lake or sea",
        "other": "anything else",
    ]

    /// GPS (or the owner) puts the photo on the ground at walking pace or slower, outside any
    /// airport and flight: then it was not taken in a cabin in flight. Moves on both sides within
    /// 30 minutes, where known, are under 20 km/h, and at least one of them moved at all: a phone
    /// that kept one fix through a flight gives the same coordinate again, which says nothing about
    /// speed. Without a place store there is no airport test, and nothing is ruled out.
    public static func rulesOutCabin(_ context: PhotoContext) -> Bool {
        guard context.position.source == .gps || context.position.source == .owner, context.position.placesChecked,
              context.position.airport == nil, !context.route.inFlightWindow else { return false }
        let hops = [context.route.before, context.route.after].compactMap { $0 }.filter { $0.seconds <= 30 * 60 }
        let moved = hops.filter { $0.meters >= heldMeters }
        return !moved.isEmpty && hops.allSatisfy { $0.kmh < 20 }
    }
    /// Closer than this, two fixes are the same fix held, not a move.
    static let heldMeters = 1.0

    /// The setting question, with the photo's context when there is one (cabin left out where it rules
    /// it out); without one, the same closed question about the image alone.
    public static func question(context: PhotoContext?, image: Data, fields: PhotoContext.Fields = fields) -> LocalAIQuestion {
        let ruledOut = context.map(rulesOutCabin) ?? false
        let choices = settings.filter { !(ruledOut && $0 == cabin) }.map { LocalAIChoice(id: $0, label: labels[$0] ?? $0) }
        return .init(task: task, version: version, question: "Where was this photo taken? Choose the setting the image shows."
            + (context == nil ? "" : " Weigh the computed facts with the image: a cabin in flight usually comes with aircraft speed."),
            choices: choices, context: context, fields: fields, images: [image])
    }

    /// The scene a pick makes, with what was asked; "none" is kept as "other".
    public static func reading(_ verdict: LocalAIVerdict) -> PhotoSceneReading {
        var reading = PhotoSceneReading(setting: verdict.choice ?? "other", model: verdict.model, answer: verdict.raw, confidence: verdict.confidence)
        reading.inputSummary = verdict.input.summary
        reading.version = verdict.input.version
        return reading
    }
}

extension LibrarySession {
    /// What the place store says at a point, read through one reader; nil without a store, and for a
    /// store that holds no stops (a hosted pack): a photo's context names the station it was taken by,
    /// and one read without stops would say there was none.
    static func placeLookup(_ places: OfflinePlaceStore?) -> ((GeoCoordinate) -> PhotoContext.PlaceLookup?)? {
        guard let places = places?.forTransit, let reader = try? places.reader() else { return nil }
        let pool = PlaceReaderPool(places, first: reader)
        return { point in pool.using { PhotoContext.PlaceLookup.reading($0, at: point) } }
    }

    /// Readers of one place store, each used by one thread at a time: a thread takes a free one, or opens
    /// another, or (when no more open) waits for one to be put back. Every reader answers alike.
    final class PlaceReaderPool: @unchecked Sendable {
        private let places: OfflinePlaceStore
        private let condition = NSCondition()
        private var free: [OfflinePlaceStore.Reader]
        private var opening = true
        init(_ places: OfflinePlaceStore, first: OfflinePlaceStore.Reader) { self.places = places; free = [first] }
        func using<T>(_ body: (OfflinePlaceStore.Reader) -> T) -> T {
            condition.lock()
            var reader = free.popLast()
            let open = reader == nil && opening
            while reader == nil && !open { condition.wait(); reader = free.popLast() }
            condition.unlock()
            if reader == nil {
                reader = try? places.reader()
                if reader == nil {
                    condition.lock(); opening = false
                    while free.isEmpty { condition.wait() }
                    reader = free.popLast(); condition.unlock()
                }
            }
            let value = body(reader!)
            condition.lock(); free.append(reader!); condition.signal(); condition.unlock()
            return value
        }
    }

    /// Photos whose GPS fix the camera likely held while the traveller moved (`PhotoFixRepeat`):
    /// their positions are left out of every context.
    func heldFixPhotos(_ workspace: TripWorkspace, devices: [UUID: String]) -> Set<UUID> {
        Set(PhotoFixRepeat.flags(photos: workspace.photos, devices: devices).keys)
    }

    /// What a job's questions about a trip take their context from: its cameras, its held fixes and its
    /// kept scenes, read once. `days` are the chronology's (empty: the trip's own, without local times).
    func localAIContextSource(workspace: TripWorkspace, days: [TripRecallDay], places: OfflinePlaceStore?) throws -> LocalAIContextSource {
        try localAIContextSource(workspace: workspace, days: days, lookup: Self.placeLookup(places), lookupSideBySide: true)
    }

    func localAIContextSource(workspace: TripWorkspace, days: [TripRecallDay],
        lookup: ((GeoCoordinate) -> PhotoContext.PlaceLookup?)?, lookupSideBySide: Bool = false) throws -> LocalAIContextSource {
        let ids = Set(workspace.photos.map(\.id))
        let devices = try cameraKeys(ids: ids)
        return LocalAIContextSource(workspace: workspace, days: days, lookup: lookup, devices: devices,
            hidden: heldFixPhotos(workspace, devices: devices), scenes: try photoScenes(ids: ids), lookupSideBySide: lookupSideBySide)
    }

    /// The photos whose kept reading of `task` answered its current `version`.
    func answeredCurrently(task: String, version: Int, among ids: Set<UUID>? = nil) throws -> Set<UUID> {
        Set(try localAIReadings(task: task, photoIDs: ids).filter { $0.version == version }.flatMap(\.photoIDs))
    }

    /// The photos whose scene was asked under the current question: read (the version is kept on the
    /// scene), or kept as a lost or unreadable answer.
    func scenesAskedCurrently(among ids: Set<UUID>? = nil) throws -> Set<UUID> {
        let read = try photoSceneRecords(ids: ids).filter { $0.value.version == PhotoSceneContext.version }.keys
        return Set(read).union(try answeredCurrently(task: PhotoSceneContext.task, version: PhotoSceneContext.version, among: ids))
    }

    /// Asks the scene of one photo (with its context from `source`, or about the image alone without
    /// one) and keeps what came back: a scene (with the question's version) for an answer, and a reading
    /// for a lost or unreadable one, so it is not sent again on its own. Nil when the photo has no
    /// preview. The scene question of every job goes through here.
    func askScene(_ id: UUID, source: LocalAIContextSource?, ask: LocalAIAsker) async throws -> LocalAIAnswer<LocalAIVerdict>? {
        guard let data = thumbnailData(for: id) else { return nil }
        let context = source?.context(id, fields: PhotoSceneContext.fields)
        let question = PhotoSceneContext.question(context: context, image: data)
        let answer = await ask(question)
        try Task.checkCancellation()
        switch answer {
        case .answered(let verdict): try recordPhotoScene(photoID: id, reading: PhotoSceneContext.reading(verdict))
        case .answerLost, .invalid:
            if let reading = LocalAIReading(answer, task: PhotoSceneContext.task, photoIDs: [id], input: question.inputSummary) {
                try recordLocalAIReading(reading)
            }
        case .notSent: break
        }
        return answer
    }

    /// Scenes of a trip read under an older question, to be asked again, `limit` at a time: first those
    /// of the photos that decide its moves (`moveDecidingPhotos`: the ends of every move faster than a
    /// walk, and the photos taken during it), then those whose old scene says a vehicle, a train, an
    /// aircraft or an airport, then the rest; earliest first within each. A photo whose scene request
    /// once came back lost or unreadable is left out (`readPhotoScenesKeepingOutcomes` never sends it on
    /// its own, so it would only hold a place others could use), and so is any in `excluding`.
    public func staleScenePhotos(workspace: TripWorkspace, limit: Int = LocalAIAsk.staleLimit, excluding: Set<UUID> = []) throws -> [UUID] {
        let ids = Set(workspace.photos.map(\.id))
        let current = try scenesAskedCurrently(among: ids).union(unconfirmedScenePhotoIDs()).union(excluding)
        let scenes = try photoScenes(ids: ids)
        let moving: Set<String> = ["aircraft_cabin_in_flight", "aircraft_on_ground", "airport", "train_or_station", "vehicle"]
        let deciding = Set(moveDecidingPhotos(workspace: workspace))
        func tier(_ photo: TripPhotoMoment) -> Int { deciding.contains(photo.id) ? 0 : moving.contains(scenes[photo.id]!) ? 1 : 2 }
        let stale = workspace.photos.filter { scenes[$0.id] != nil && !current.contains($0.id) && $0.time != nil }
            .sorted { (tier($0), $0.time!) < (tier($1), $1.time!) }
        return Array(stale.prefix(limit).map(\.id))
    }

    /// How a run of `rereadStaleScenes` ended.
    public enum StaleSceneRunEnd: Equatable, Sendable {
        /// Every stale scene was tried once.
        case finished
        /// `proceed` said stop (cancelled, the trip changed, the switch went off).
        case stopped
        /// The model stopped answering: the rest keep their old scene for another time.
        case stalled
        /// Nothing was sent (no local model running): nothing was changed.
        case noModel
    }

    /// Asks the stale scenes of `workspace` again (`staleScenePhotos` order, computed once), `batch` at a
    /// time, each with its context, until all were tried once. `proceed` is awaited before every batch and
    /// ends the run when false (it is where the caller waits for idle). A photo without a preview cannot be
    /// asked and is passed over, not taken for the end of the run. `progress` gets (tried so far, total)
    /// before each batch. A scene whose new answer is lost or unreadable keeps its old one.
    @discardableResult public func rereadStaleScenes(workspace: TripWorkspace, days: [TripRecallDay], places: OfflinePlaceStore?,
        batch size: Int = 12, ask: LocalAIAsker, workspaceNow: ((LibrarySession) throws -> TripWorkspace)? = nil, proceed: @Sendable () async -> Bool = { true },
        progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> (read: Int, unanswered: Int, skipped: Int, end: StaleSceneRunEnd) {
        let all = try staleScenePhotos(workspace: workspace, limit: .max)
        var tried = 0, read = 0, unanswered = 0, skipped = 0
        let tripID = workspace.revision.trip.id
        while tried < all.count {
            guard await proceed() else { return (read, unanswered, skipped, .stopped) }
            try Task.checkCancellation()
            let batch = Array(all[tried..<min(tried + max(size, 1), all.count)])
            progress?(tried, all.count)
            tried += batch.count
            let askable = batch.filter { thumbnailData(for: $0) != nil }
            skipped += batch.count - askable.count
            guard !askable.isEmpty else { continue }
            // Each batch carries the trip as it stands now (`workspaceNow`: the stored trip unless a caller supplies it).
            let now = try workspaceNow?(self) ?? tripWorkspace(tripID: tripID)
            let result = try await readPhotoScenesKeepingOutcomes(askable, source: localAIContextSource(workspace: now, days: days, places: places), ask: ask)
            read += result.read; unanswered += result.unanswered
            if result.stalled { return (read, unanswered, skipped, .stalled) }
            if result.read == 0, result.unanswered == 0 { return (read, unanswered, skipped, .noModel) }
        }
        return (read, unanswered, skipped, .finished)
    }

    /// Stored "cabin in flight" scenes of a trip that the computed context rules out, with the
    /// place store's airport test. Reads only; none without a place store.
    public func cabinScenesRuledOut(workspace: TripWorkspace, days: [TripRecallDay], places: OfflinePlaceStore?) throws -> [UUID] {
        guard let lookup = Self.placeLookup(places) else { return [] }
        return try cabinScenesRuledOut(workspace: workspace, days: days, lookup: lookup, lookupSideBySide: true)
    }

    /// `lookupSideBySide`: `lookup` may be asked from several threads at once (`placeLookup`'s).
    func cabinScenesRuledOut(workspace: TripWorkspace, days: [TripRecallDay], lookup: @escaping (GeoCoordinate) -> PhotoContext.PlaceLookup?,
                             lookupSideBySide: Bool = false) throws -> [UUID] {
        let ids = Set(workspace.photos.map(\.id))
        let cabins = try photoScenes(ids: ids).filter { $0.value == PhotoSceneContext.cabin }.map(\.key)
        guard !cabins.isEmpty else { return [] }
        let contexts = try localAIContextSource(workspace: workspace, days: days, lookup: lookup, lookupSideBySide: lookupSideBySide)
            .contexts(cabins, fields: [.time, .sun, .position, .places, .route])
        return workspace.photos.map(\.id).filter { id in contexts[id].map(PhotoSceneContext.rulesOutCabin) ?? false }
    }

    /// Reads again, with context, the cabin scenes the context rules out (`limit` at most), and keeps
    /// the new scene in place of the old one. An answer lost or unreadable is kept as a reading and
    /// leaves the old scene; that photo is not asked again on its own. Without a place store, or
    /// when `ask` answers `.notSent` (switch off, no model), nothing is read or written.
    @discardableResult public func rereadRuledOutScenes(workspace: TripWorkspace, days: [TripRecallDay],
        places: OfflinePlaceStore?, limit: Int = 40, ask: LocalAIAsker) async throws -> (read: Int, unanswered: Int) {
        guard let lookup = Self.placeLookup(places) else { return (0, 0) }
        return try await rereadRuledOutScenes(workspace: workspace, days: days, lookup: lookup, lookupSideBySide: true, limit: limit, ask: ask)
    }

    func rereadRuledOutScenes(workspace: TripWorkspace, days: [TripRecallDay], lookup: @escaping (GeoCoordinate) -> PhotoContext.PlaceLookup?,
        lookupSideBySide: Bool = false, limit: Int = 40, ask: LocalAIAsker) async throws -> (read: Int, unanswered: Int) {
        let asked = try scenesAskedCurrently()
        let wanted = try cabinScenesRuledOut(workspace: workspace, days: days, lookup: lookup, lookupSideBySide: lookupSideBySide)
            .filter { !asked.contains($0) }.prefix(limit)
        return try await rereadScenes(Array(wanted), source: try localAIContextSource(workspace: workspace, days: days, lookup: lookup,
            lookupSideBySide: lookupSideBySide), ask: ask)
    }

    /// Asks the scenes of `wanted` again with their context and keeps each answer (`askScene`). Nothing
    /// is read when `ask` answers `.notSent` three times before anything came back.
    func rereadScenes(_ wanted: [UUID], source: LocalAIContextSource, ask: LocalAIAsker) async throws -> (read: Int, unanswered: Int) {
        var read = 0, unanswered = 0, notSent = 0
        for id in wanted {
            try Task.checkCancellation()
            switch try await askScene(id, source: source, ask: ask) {
            case nil: continue
            case .notSent?:
                notSent += 1
                if read == 0, unanswered == 0, notSent >= 3 { return (0, 0) }
            case .answered?: read += 1
            case .answerLost?, .invalid?: unanswered += 1
            }
        }
        return (read, unanswered)
    }
}
