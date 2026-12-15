import Foundation

/// The local-model features of the main flow. Local AI is an advanced option: each feature is off
/// until the owner turns it on in Settings, and installing or picking a model never starts one.
public enum LocalAIFeature: String, CaseIterable, Sendable {
    case sceneReading = "recall.scenes.background"
    /// Reading the open trip's photos on its own while the app is idle (`sceneReading` must be on too).
    /// Off by default on every Mac, so idle reading never starts unasked. With it off the
    /// model still reads the moving photos during 경로 다시 찾기 while `sceneReading` is on.
    case idleReading = "recall.scenes.idle"

    public var defaultsKey: String { rawValue }
    public var isOnByDefault: Bool { false }
    /// The default before 1.0, when reading scenes started on its own. A Mac that used Journey then keeps it.
    var earlierDefault: Bool { self == .sceneReading }
    public func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: rawValue) as? Bool ?? isOnByDefault }

    /// Run once at launch, before anything reads a switch. A switch the owner never touched is written
    /// down now: with its earlier default when this Mac has used Journey before (any of
    /// `earlierUseKeys` is set, such as the remembered library), so an existing install behaves as it
    /// did; otherwise off. A switch already written, by the owner or by an earlier launch, is left
    /// alone, so a new install stays off after its first library is made.
    public static func settleSwitches(in defaults: UserDefaults = .standard, earlierUseKeys: [String]) {
        let usedBefore = earlierUseKeys.contains { defaults.object(forKey: $0) != nil }
        for feature in allCases where defaults.object(forKey: feature.rawValue) == nil {
            defaults.set(usedBefore ? feature.earlierDefault : feature.isOnByDefault, forKey: feature.rawValue)
        }
    }
}

/// What became of one request to the local model.
public enum LocalAIAnswer<Value: Sendable>: Sendable {
    case answered(Value)
    /// Nothing reached the model (not running, no model): asking again later is safe.
    case notSent
    /// The request went out and its answer never came back.
    case answerLost(model: String)
    /// The model answered in a form that cannot be read. The text is kept as it came.
    case invalid(raw: String, model: String)
}

/// A request whose answer was lost or unreadable. It is kept so the request is not sent again on
/// its own, and so an unreadable answer stays available exactly as the model wrote it.
public struct AIRequestOutcome: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case resultUnconfirmed, invalidAnswer }
    public let photoID: UUID
    public let feature: String
    public let status: Status
    public let rawText: String
    public let model: String
    public let recordedAt: Date
    public var label: String { status == .resultUnconfirmed ? String(localized: "결과 미확인") : String(localized: "응답 형식 오류") }
}

extension LibrarySession {
    static let aiRequestOutcomeKind = "aiRequestOutcome"

    public func aiRequestOutcomes(feature: LocalAIFeature) throws -> [AIRequestOutcome] {
        try database.entities(Self.aiRequestOutcomeKind, as: AIRequestOutcome.self).filter { $0.feature == feature.rawValue }
    }

    public func recordAIRequestOutcome(photoID: UUID, feature: LocalAIFeature, status: AIRequestOutcome.Status, rawText: String, model: String) throws {
        let outcome = AIRequestOutcome(photoID: photoID, feature: feature.rawValue, status: status,
            rawText: String(rawText.prefix(8_000)), model: model, recordedAt: Date())
        try database.insert(outcome, id: UUID(), kind: Self.aiRequestOutcomeKind)
    }

    /// The owner asks again: the kept outcomes of `feature` go, and those photos count as unread.
    @discardableResult public func forgetAIRequestOutcomes(feature: LocalAIFeature) throws -> Int {
        let outcomes = try aiRequestOutcomes(feature: feature)
        guard !outcomes.isEmpty else { return 0 }
        let photoIDs = Set(outcomes.map(\.photoID))
        try database.execute("BEGIN IMMEDIATE")
        do {
            for row in try database.rows("SELECT payload FROM entities WHERE kind=?", [.text(Self.aiRequestOutcomeKind)]) {
                guard let outcome = try? JSONDecoder().decode(AIRequestOutcome.self, from: row), outcome.feature == feature.rawValue else { continue }
                try database.execute("DELETE FROM entities WHERE kind=? AND payload=?", [.text(Self.aiRequestOutcomeKind), .data(row)])
            }
            if feature == .sceneReading {
                // A scene kept as "no usable answer" for these photos is what stops the automatic re-read.
                for (id, setting) in try photoScenes(ids: photoIDs) where setting.isEmpty {
                    try database.execute("DELETE FROM entities WHERE kind='photoScene' AND id=?", [.text(id.uuidString)])
                }
            }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return photoIDs.count
    }

    /// Reads and keeps the scenes of `ids`. A request that was never sent is simply tried next time;
    /// one whose answer was lost or unreadable is kept as such and is not sent again on its own.
    /// Returns how many scenes were read and how many requests ended without a usable answer.
    /// After `lostAnswerLimit` answers lost in a row the model is taken as stalled: the run stops
    /// there, so the photos after them stay unread instead of each waiting out a timeout.
    public static let lostAnswerLimit = 3
    /// Each question carries the photo's context in trip `tripID` as it stands now, over `days` (the
    /// chronology's; empty: the trip's own) with the names `places` holds; without a trip it is about
    /// the image alone.
    @discardableResult public func readPhotoScenesKeepingOutcomes(_ ids: [UUID], tripID: UUID? = nil, days: [TripRecallDay] = [],
        places: OfflinePlaceStore? = nil, ask: LocalAIAsker,
        progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> (read: Int, unanswered: Int, stalled: Bool) {
        let source = try tripID.map { try localAIContextSource(workspace: tripWorkspace(tripID: $0), days: days, places: places) }
        return try await readPhotoScenesKeepingOutcomes(ids, source: source, ask: ask, progress: progress)
    }

    func readPhotoScenesKeepingOutcomes(_ ids: [UUID], source: LocalAIContextSource?, ask: LocalAIAsker,
        progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> (read: Int, unanswered: Int, stalled: Bool) {
        var read = 0, unanswered = 0, notSent = 0, lostInARow = 0
        // A photo whose earlier request was lost or unreadable is not sent again on its own.
        let asked = try unconfirmedScenePhotoIDs()
        for (index, id) in ids.enumerated() {
            try Task.checkCancellation()
            progress?(index, ids.count)
            guard !asked.contains(id), let answer = try await askScene(id, source: source, ask: ask) else { continue }
            if case .answerLost = answer { lostInARow += 1 } else { lostInARow = 0 }
            switch answer {
            case .answered: read += 1
            case .notSent:
                notSent += 1
                // Three in a row before anything was read: no local model is running.
                if read == 0, unanswered == 0, notSent >= 3 { progress?(ids.count, ids.count); return (read, unanswered, false) }
            case .answerLost(let model):
                try recordAIRequestOutcome(photoID: id, feature: .sceneReading, status: .resultUnconfirmed, rawText: "", model: model)
                try recordPhotoScene(photoID: id, setting: "", model: model); unanswered += 1
                if lostInARow >= Self.lostAnswerLimit { progress?(ids.count, ids.count); return (read, unanswered, true) }
            case .invalid(let raw, let model):
                try recordAIRequestOutcome(photoID: id, feature: .sceneReading, status: .invalidAnswer, rawText: raw, model: model)
                try recordPhotoScene(photoID: id, setting: "", model: model); unanswered += 1
            }
        }
        progress?(ids.count, ids.count)
        return (read, unanswered, false)
    }
}
