import Foundation

/// One answer of the local model about whether two photos were taken at the same place, kept with
/// what was asked, the answer as it came, the confidence the model gave and the feature distance that
/// left the pair open. Records are only ever added; the latest for a pair is the one in use.
public struct PhotoSamePlaceRecord: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable { case answered, answerLost, invalidAnswer }
    public let photoIDs: [UUID]
    public let answer: PhotoSamePlace.Answer
    /// How sure the model said it was, 0…1, when it said. Never computed by the app.
    public let confidence: Double?
    public let model: String
    public let readAt: Date
    public let input: String
    public let rawAnswer: String
    public let outcome: Outcome
    public let featureDistance: Double?
    public let featureAlgorithm: String
    /// The question asked (`LocalSamePlaceJudge.promptID`): answers to a wording neither current nor in
    /// `LocalSamePlaceJudge.earlierPromptIDs` are not used. Nil on a record made before it was kept.
    public let promptID: String?
}

extension LibrarySession {
    static let samePlaceKind = "photoSamePlace"
    /// New model questions per idle run: a local vision model answers one in a few seconds.
    public static let samePlaceQuestionLimit = 12
    /// A pair whose answer was lost (a timeout while the model loads, say) is asked again after this long.
    public static let samePlaceLostAnswerRetry: TimeInterval = 24 * 3_600

    /// The model answer in use for each pair (`PhotoSamePlace.pairKey`), unreadable ones included (as
    /// unsure) so that they are not asked again on their own: to the current question
    /// (`LocalSamePlaceJudge.promptID`), or else to an earlier one still used, which stands until an
    /// answer to the current one comes. An answer that came always stands over one that did not: a
    /// lost or unreadable ask under the current question never hides an earlier answer, and a lost one
    /// is in use only while the pair has no other.
    public func samePlaceRecords() throws -> [String: PhotoSamePlaceRecord] {
        try samePlaceRecordsByPair().mapValues(\.inUse)
    }

    /// Each pair's record in use and, when it was asked under the current question, that ask (an answer
    /// over one that did not come, then the latest).
    func samePlaceRecordsByPair() throws -> [String: (inUse: PhotoSamePlaceRecord, asked: PhotoSamePlaceRecord?)] {
        func current(_ record: PhotoSamePlaceRecord) -> Bool { record.promptID == LocalSamePlaceJudge.promptID }
        func rank(_ record: PhotoSamePlaceRecord) -> Int {
            switch record.outcome { case .answered: 2; case .invalidAnswer: 1; case .answerLost: 0 }
        }
        var result: [String: (inUse: PhotoSamePlaceRecord, asked: PhotoSamePlaceRecord?)] = [:]
        for record in try database.entities(Self.samePlaceKind, as: PhotoSamePlaceRecord.self)
            where record.photoIDs.count == 2 && (current(record) || record.promptID.map(LocalSamePlaceJudge.earlierPromptIDs.contains) == true) {
            let key = PhotoSamePlace.pairKey(record.photoIDs[0], record.photoIDs[1])
            var asked = result[key]?.asked
            if current(record), asked.map({ (rank($0), $0.readAt) <= (rank(record), record.readAt) }) ?? true { asked = record }
            guard let held = result[key]?.inUse else { result[key] = (record, asked); continue }
            let holds = (rank(held), current(held) ? 1 : 0, held.readAt) > (rank(record), current(record) ? 1 : 0, record.readAt)
            result[key] = (holds ? held : record, asked)
        }
        return result
    }

    /// The model's usable answers, as `PhotoSamePlace` reads them; `currentOnly`: only those to the current question.
    public func samePlaceReadings(currentOnly: Bool = false) throws -> [String: PhotoSamePlace.Reading] {
        try samePlaceRecords().compactMapValues { record in
            guard record.outcome == .answered, let confidence = record.confidence,
                  !currentOnly || record.promptID == LocalSamePlaceJudge.promptID else { return nil }
            return PhotoSamePlace.Reading(photoIDs: record.photoIDs, answer: record.answer, confidence: confidence, model: record.model)
        }
    }

    /// `input` is what was sent (`LocalAIInput.summary` and the question's version).
    public func recordSamePlace(_ a: UUID, _ b: UUID, answer: LocalAIAnswer<LocalSamePlaceJudge.Answer>, featureDistance: Double?,
        input: String = "사진 미리보기 2장 · 같은 곳인지 묻는 질문 v\(LocalSamePlaceJudge.version)", promptID: String = LocalSamePlaceJudge.promptID) throws {
        let ids = [a, b].sorted { $0.uuidString < $1.uuidString }
        let record: PhotoSamePlaceRecord
        switch answer {
        case .notSent: return
        case .answered(let value):
            record = .init(photoIDs: ids, answer: value.same, confidence: value.confidence, model: value.model, readAt: Date(),
                input: input, rawAnswer: String(value.raw.prefix(2_000)), outcome: .answered,
                featureDistance: featureDistance, featureAlgorithm: SharedPhotoFeatureStore.algorithm, promptID: promptID)
        case .answerLost(let model):
            record = .init(photoIDs: ids, answer: .unsure, confidence: nil, model: model, readAt: Date(), input: input,
                rawAnswer: "", outcome: .answerLost, featureDistance: featureDistance, featureAlgorithm: SharedPhotoFeatureStore.algorithm,
                promptID: promptID)
        case .invalid(let raw, let model):
            record = .init(photoIDs: ids, answer: .unsure, confidence: nil, model: model, readAt: Date(), input: input,
                rawAnswer: String(raw.prefix(2_000)), outcome: .invalidAnswer, featureDistance: featureDistance,
                featureAlgorithm: SharedPhotoFeatureStore.algorithm, promptID: promptID)
        }
        try database.insert(record, id: UUID(), kind: Self.samePlaceKind)
    }

    /// The kept visual features of `photoIDs` (none is computed here).
    nonisolated func samePlacePhotos(_ photoIDs: some Sequence<UUID>) -> [UUID: PhotoSamePlace.Photo] {
        SharedPhotoFeatureStore.kept(photoIDs, thumbnail: thumbnailURL, cache: SharedPhotoFeatureStore.cacheURL(library: url), in: keptFeatures)
    }

    /// The judge `RecallPhotoStays` asks about a photo recorded off a stay: does it clearly show the
    /// place of the stay's photos. Nil when no photo has a kept feature. A kept model answer counts
    /// only beside a clear feature witness (`PhotoSamePlace.blockConsensus`). `borderline` collects
    /// the pairs whose answer could settle a photo (photo, closest open stay photo).
    func samePlaceStayJudge(photoIDs: Set<UUID>, readings: [String: PhotoSamePlace.Reading],
        borderline: ((UUID, UUID, Double?) -> Void)? = nil) -> ((UUID, [UUID]) -> Bool)? {
        // Read lazily: only photos recorded off a stay, and their stay's, are ever compared.
        let cache = SharedPhotoFeatureStore.cacheURL(library: url)
        guard SharedPhotoFeatureStore.key(of: cache) != nil else { return nil }
        var known: [UUID: PhotoSamePlace.Photo?] = [:]
        func lookup(_ id: UUID) -> PhotoSamePlace.Photo? {
            if let held = known[id] { return held }
            let found = photoIDs.contains(id) ? samePlacePhotos([id])[id] : nil
            known[id] = .some(found)
            return found
        }
        return { photoID, stayIDs in
            guard let photo = lookup(photoID) else { return false }
            let witnesses = stayIDs.filter { $0 != photoID }.compactMap { lookup($0) }
            guard !witnesses.isEmpty else { return false }
            let consensus = PhotoSamePlace.blockConsensus([photo] + witnesses, anchors: Set(witnesses.map(\.id)), readings: readings)
            if let nearest = consensus.borderline[photoID], let other = lookup(nearest) {
                borderline?(photoID, nearest, photo.vector.flatMap { a in other.vector.flatMap { PhotoSamePlace.distance(a, $0) } })
            }
            return consensus.verdicts[photoID]?.isClearlySame ?? false
        }
    }

    /// The hook for a block's place rule: of a block's photos (`photoIDs`), those whose position strays
    /// from the block (`strays`) yet whose content clearly shows the place of the others, with the
    /// evidence. Kept features and kept model answers only; nothing is computed or asked here.
    public func samePlaceConfirmedStrays(photoIDs: [UUID], strays: Set<UUID>) throws -> [UUID: PhotoSamePlace.Verdict] {
        let photos = samePlacePhotos(photoIDs)
        let block = photoIDs.compactMap { photos[$0] }
        return PhotoSamePlace.confirmedStrays(block, strays: strays, readings: try samePlaceReadings())
    }

    /// Computes the visual features of the trip's located photos that do not have one yet: at most
    /// `limit` per call, so a large trip is completed over several calls. Returns how many were
    /// computed and how many are still to do.
    public nonisolated func prepareSamePlaceFeatures(tripID: UUID, limit: Int = 4_000,
        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> (computed: Int, pending: Int) {
        let workspace = try await tripWorkspace(tripID: tripID)
        let located = Set(workspace.observations.compactMap { $0.origin != .timelineDerived && !$0.coordinate.isNullIsland ? $0.recallPhotoID : nil })
        let ids = workspace.photos.filter { located.contains($0.id) }.sorted { ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }.map(\.id)
        let cache = SharedPhotoFeatureStore.cacheURL(library: url)
        // Each photo's kept feature is looked up alone (its thumbnail's file looked at): runs of photos side by
        // side, joined in order.
        let run = max(64, ids.count / (RoutingTuning.workers * 4) + 1)
        let missing = ParallelWork.mapInOrder(Array(stride(from: 0, to: ids.count, by: run))) { start in
            ids[start..<min(start + run, ids.count)].filter { samePlacePhotos([$0])[$0] == nil }
        }.flatMap { $0 }
        guard !missing.isEmpty else { return (0, 0) }
        let features = try await SharedPhotoFeatureStore.vectors(for: missing, thumbnail: thumbnailURL, cache: cache, limit: limit, progress: progress)
        let pending = missing.filter { features.vectors[$0] == nil && !features.missing.contains($0) }.count
        return (features.computed, pending)
    }

    /// The pairs of the trip's photos worth asking the local model about, closest first: a photo
    /// recorded off a stay that one stay photo clearly matches by feature, and the next closest stay
    /// photo, which the feature left open. Pairs asked before are left out, except a lost answer
    /// older than `samePlaceLostAnswerRetry`; pairs answered only under an earlier question come after
    /// the others, so they are asked again a few at a time.
    public func samePlaceQuestions(tripID: UUID, now: Date = Date()) throws -> [(UUID, UUID, Double?)] {
        let workspace = try tripWorkspace(tripID: tripID)
        let records = try samePlaceRecordsByPair()
        var pairs: [String: (UUID, UUID, Double?)] = [:], stale: [String: (UUID, UUID, Double?)] = [:]
        func add(_ photo: UUID, _ nearest: UUID, _ distance: Double?) {
            let key = PhotoSamePlace.pairKey(photo, nearest)
            if let held = records[key] {
                // Asked under the current question: again only once a lost answer is old enough.
                if let asked = held.asked {
                    if asked.outcome != .answerLost || now.timeIntervalSince(asked.readAt) < Self.samePlaceLostAnswerRetry { return }
                } else { if stale[key] == nil { stale[key] = (photo, nearest, distance) }; return }
            }
            if pairs[key] == nil { pairs[key] = (photo, nearest, distance) }
        }
        // Only the photos a stay may hold or leave by its content. (The strays GPS already put in a
        // stay are a block place rule's to ask about, once one uses `samePlaceConfirmedStrays`.)
        // Answers to an earlier question are set aside here, so the pairs they settled come up to be asked again.
        _ = try recallPhotoStays(workspace: workspace, readings: try samePlaceReadings(currentOnly: true), borderline: add)
        func closest(_ values: Dictionary<String, (UUID, UUID, Double?)>.Values) -> [(UUID, UUID, Double?)] {
            values.sorted { ($0.2 ?? 2) == ($1.2 ?? 2) ? PhotoSamePlace.pairKey($0.0, $0.1) < PhotoSamePlace.pairKey($1.0, $1.1) : ($0.2 ?? 2) < ($1.2 ?? 2) }
        }
        return closest(pairs.values) + closest(stale.values).prefix(LocalAIAsk.staleLimit)
    }

    /// Asks `ask` (the local model) about the trip's open pairs, each with the context
    /// `LocalSamePlaceJudge.fields` names over `days` (the chronology's; empty: the trip's own; none is
    /// sent now), and keeps each answer. Returns how many pairs were answered.
    @discardableResult public func askSamePlaceQuestions(tripID: UUID, days: [TripRecallDay] = [], limit: Int = LibrarySession.samePlaceQuestionLimit,
        ask: LocalAIAsker, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Int {
        let questions = Array(try samePlaceQuestions(tripID: tripID).prefix(max(0, limit)))
        guard !questions.isEmpty else { return 0 }
        let sends = !LocalSamePlaceJudge.fields.union(LocalSamePlaceJudge.companionFields).isEmpty
        let source = sends ? try localAIContextSource(workspace: tripWorkspace(tripID: tripID), days: days, lookup: nil) : nil
        return try await askSamePlace(questions, source: source, ask: ask, progress: progress)
    }

    /// Asks about `questions` in order and keeps each answer. Nothing more is sent when the first three
    /// find no model; after `lostAnswerLimit` lost answers in a row the run stops.
    func askSamePlace(_ questions: [(UUID, UUID, Double?)], source: LocalAIContextSource?, ask: LocalAIAsker,
        progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Int {
        var answered = 0, notSent = 0, lostInARow = 0
        let fields = LocalSamePlaceJudge.fields.union(LocalSamePlaceJudge.companionFields)
        for (index, (a, b, distance)) in questions.enumerated() {
            try Task.checkCancellation()
            progress?(index, questions.count)
            guard let first = thumbnailData(for: a), let second = thumbnailData(for: b) else { continue }
            let question = LocalSamePlaceJudge.question(first, second,
                contexts: (source?.context(a, fields: fields), source?.context(b, fields: fields)))
            let answer = LocalSamePlaceJudge.outcome(await ask(question))
            try Task.checkCancellation()
            switch answer {
            case .notSent:
                notSent += 1
                if answered == 0, notSent >= 3 { progress?(questions.count, questions.count); return 0 }
                continue
            case .answerLost: lostInARow += 1
            case .answered: lostInARow = 0; answered += 1
            case .invalid: lostInARow = 0
            }
            try recordSamePlace(a, b, answer: answer, featureDistance: distance, input: question.inputSummary.summary + " v\(question.version)")
            if lostInARow >= Self.lostAnswerLimit { break }
        }
        progress?(questions.count, questions.count)
        return answered
    }
}
