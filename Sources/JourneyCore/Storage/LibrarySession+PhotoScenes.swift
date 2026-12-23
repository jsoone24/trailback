import Foundation

/// Where a photo was taken as the local vision model reads it (inside a train, a car, a plane,
/// an airport, a street…). Read once per photo and kept, so a trip's moves can be told apart
/// (a train from a drive) without asking the model again.
public struct PhotoScene: Codable, Equatable, Sendable {
    public let photoID: UUID
    /// One of LocalPhotoPlaceJudge's settings, or "" when the model gave no usable answer.
    public let setting: String
    /// The model that answered, as Ollama named it. Older records say "local".
    public let model: String
    public let readAt: Date
    /// What was sent: which image and which question. Absent on older records.
    public var input: String? = nil
    /// The model's answer exactly as it came, kept apart from the setting read from it.
    public var answer: String? = nil
    /// How sure the model said it was, from 0 to 1, when it said. Never computed by the app.
    public var confidence: Double? = nil
    /// The version of the scene question it answered (`PhotoSceneContext.version`); nil before versions (1).
    public var version: Int? = nil
}

/// One answer of the local model about where a photo was taken: the setting it chose, with the
/// model's name, its answer as written and the confidence it gave.
public struct PhotoSceneReading: Equatable, Sendable {
    public let setting: String
    public let model: String
    public let answer: String
    public let confidence: Double?
    public static let input = "사진 미리보기 1장 · 촬영 장소 분류 질문(장소 종류와 확신도)"
    /// What was sent, when the question carried more than the plain one (`LocalAIInput.summary`).
    public var inputSummary: String? = nil
    /// The version of the question answered.
    public var version: Int? = nil
    public init(setting: String, model: String, answer: String = "", confidence: Double? = nil) {
        self.setting = setting; self.model = model; self.answer = answer; self.confidence = confidence
    }
}

extension LibrarySession {
    /// The kept readings themselves, with model, answer and confidence.
    public func photoSceneRecords(ids: Set<UUID>? = nil) throws -> [UUID: PhotoScene] {
        var result: [UUID: PhotoScene] = [:]
        for scene in try database.entities("photoScene", as: PhotoScene.self)
            where !scene.setting.isEmpty && ids?.contains(scene.photoID) ?? true { result[scene.photoID] = scene }
        return result
    }

    /// The photos among `ids` whose scene was kept after `date` (a usable one: an empty reading is not a scene).
    /// Every scene row is scanned for its time, but only the newer ones are decoded.
    public func photosWithScenesRead(after date: Date, among ids: Set<UUID>) throws -> Set<UUID> {
        let rows = try database.rows("SELECT payload FROM entities WHERE kind='photoScene' AND "
            + "CAST(json_extract(CAST(payload AS TEXT),'$.readAt') AS REAL) > ?", [.real(date.timeIntervalSinceReferenceDate)])
        return Set(try database.decodeAll(rows, as: PhotoScene.self).filter { !$0.setting.isEmpty && ids.contains($0.photoID) }.map(\.photoID))
    }

    public func photoScenes(ids: Set<UUID>? = nil) throws -> [UUID: String] {
        // Every reading of the library, decoded once while the library stays as it is (a reading counts as a change):
        // the road plan asks for them three times and a large library holds tens of thousands.
        // Readings not kept yet: a call for some photos reads only their records, not every photo's.
        if let ids, !hasKeptScenes, let some = try? remembered(\.someScenes, key: ids, same: ==, { try readPhotoScenes(ids: ids) }) { return some }
        let all = try remembered(\.scenes, key: true, same: ==) { try readPhotoScenes() }
        guard let ids else { return all }
        return all.filter { ids.contains($0.key) }
    }

    /// Whether every reading of the library is kept for the library as it stands.
    private var hasKeptScenes: Bool {
        guard let entry = routingMemo.scenes, let now = try? database.cacheStamp(ignoringReadings: false) else { return false }
        return entry.stamp == now
    }

    private func readPhotoScenes(ids: Set<UUID>? = nil) throws -> [UUID: String] {
        var result: [UUID: String] = [:]
        // SQLite pulls the two fields out of each record, which is several times quicker than decoding every record of a
        // large library; any record it cannot give both of is read the long way, as before.
        if let pairs = try? database.photoSceneSettings(ids: ids), !pairs.contains(where: { $0.photoID == nil || $0.setting == nil }) {
            for pair in pairs { if let id = pair.photoID, let setting = pair.setting, !setting.isEmpty, ids?.contains(id) ?? true { result[id] = setting } }
            return result
        }
        // The long way reads every record; a call for some photos leaves that to the call for all.
        if ids != nil { throw LibraryError.unavailable("photoScene") }
        // An empty reading (the model gave no answer) is not a scene: the photo stays unread so a
        // later run with the local model asks again.
        for scene in try database.entities("photoScene", as: PhotoScene.self) where !scene.setting.isEmpty {
            result[scene.photoID] = scene.setting
        }
        return result
    }

    public func recordPhotoScene(photoID: UUID, setting: String, model: String) throws {
        try recordPhotoScene(photoID: photoID, reading: .init(setting: setting, model: model))
    }

    /// Keeps the model's reading with what was asked, what it answered and how sure it said it was.
    public func recordPhotoScene(photoID: UUID, reading: PhotoSceneReading) throws {
        guard !reading.setting.isEmpty else { return }
        let scene = PhotoScene(photoID: photoID, setting: reading.setting, model: reading.model, readAt: Date(),
            input: reading.inputSummary ?? PhotoSceneReading.input, answer: reading.answer.isEmpty ? nil : String(reading.answer.prefix(2_000)),
            confidence: reading.confidence, version: reading.version)
        // One record per photo: a later reading replaces the earlier one.
        try database.execute("DELETE FROM entities WHERE kind='photoScene' AND id=?", [.text(photoID.uuidString)])
        try database.insert(scene, id: photoID, kind: "photoScene")
    }

    /// The photos of a trip whose scene decides how the traveller moved: those taken at either end
    /// of every move faster than a walk, and in between. Most useful first; already read ones left out.
    public func photosToReadForMoves(tripID: UUID) throws -> [UUID] {
        let workspace = try tripWorkspace(tripID: tripID)
        let known = try photoScenes(ids: Set(workspace.photos.map(\.id)))
        // A request whose answer was lost or unreadable is not sent again on its own.
        let asked = try unconfirmedScenePhotoIDs()
        return moveDecidingPhotos(workspace: workspace).filter { known[$0] == nil && !asked.contains($0) }
    }

    /// The photos that sit at either end of a move faster than a walk (500 m at 2 m/s or more, the
    /// trip's analysis), the two nearest each end within five minutes, and the first three taken during
    /// it: the photos whose scene decides whether the move was a flight, a train, a boat or a car. In
    /// the order of the moves, each once.
    func moveDecidingPhotos(workspace: TripWorkspace) -> [UUID] {
        let timed = workspace.photos.compactMap { photo in photo.time.map { (photo.id, $0) } }.sorted { $0.1 < $1.1 }
        guard !timed.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        var chosen: [UUID] = [], seen = Set<UUID>()
        func add(_ id: UUID) { if seen.insert(id).inserted { chosen.append(id) } }
        func near(_ time: Date, within seconds: TimeInterval) -> [UUID] {
            timed.filter { abs($0.1.timeIntervalSince(time)) <= seconds }.sorted { abs($0.1.timeIntervalSince(time)) < abs($1.1.timeIntervalSince(time)) }.prefix(2).map(\.0)
        }
        // Each move's photos are found alone: runs of moves side by side, then added in the moves' order.
        let movements = workspace.analysis?.movements ?? []
        let run = max(16, movements.count / (RoutingTuning.workers * 4) + 1)
        let found = ParallelWork.mapInOrder(Array(stride(from: 0, to: movements.count, by: run))) { start in
            movements[start..<min(start + run, movements.count)].map { movement -> [UUID] in
                let points = movement.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp }
                guard let first = points.first, let last = points.last else { return [] }
                let meters = GeoMath.distance(first.coordinate, last.coordinate), seconds = last.timestamp.timeIntervalSince(first.timestamp)
                guard meters >= 500, seconds > 0, meters / seconds >= 2.0 else { return [] }
                let ends: [UUID] = near(first.timestamp, within: 5 * 60) + near(last.timestamp, within: 5 * 60)
                // Photos taken during the move itself say most about it.
                let during: [UUID] = timed.filter { $0.1 > first.timestamp && $0.1 < last.timestamp }.prefix(3).map(\.0)
                return ends + during
            }
        }.flatMap { $0 }
        for ids in found { ids.forEach(add) }
        return chosen
    }

    /// Reads and keeps the scenes of `ids` with `read` (the local model). Stops when cancelled;
    /// what was read so far stays. Returns how many were read.
    @discardableResult public func readPhotoScenes(_ ids: [UUID], model: String,
        read: @Sendable (Data) async -> String?, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Int {
        var done = 0, misses = 0
        for (index, id) in ids.enumerated() {
            try Task.checkCancellation()
            progress?(index, ids.count)
            guard let data = thumbnailData(for: id) else { continue }
            // No answer is not kept: the photo is read again next time. Three in a row at the start
            // means no local model is running, so the rest is left for later.
            guard let setting = await read(data) else {
                misses += 1
                if done == 0, misses >= 3 { break }
                continue
            }
            try Task.checkCancellation()
            try recordPhotoScene(photoID: id, setting: setting, model: model)
            done += 1
        }
        progress?(ids.count, ids.count)
        return done
    }
}

extension LibrarySession {
    /// Photos of a trip whose scene has not been read yet, in time order.
    public func unreadScenePhotos(tripID: UUID) throws -> [UUID] {
        try unreadScenePhotos(among: tripWorkspace(tripID: tripID).photos)
    }
    /// The same for the photos of a trip already open, without reading its workspace again.
    public func unreadScenePhotos(among photos: [TripPhotoMoment]) throws -> [UUID] {
        let known = try photoScenes(ids: Set(photos.map(\.id)))
        // A request whose answer was lost or unreadable is not sent again on its own.
        let asked = try unconfirmedScenePhotoIDs()
        return photos.filter { known[$0.id] == nil && !asked.contains($0.id) }.sorted { ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }.map(\.id)
    }

    /// Photos whose scene request went out and came back lost or unreadable. Nothing sends them
    /// again on its own (not the background reading, a calculation or the train search) until the
    /// owner asks again in Settings.
    public func unconfirmedScenePhotoIDs() throws -> Set<UUID> {
        Set(try aiRequestOutcomes(feature: .sceneReading).map(\.photoID))
    }
}
