import CoreGraphics
import Foundation
import ImageIO

/// What the local vision model read in a landmark visit's photos: whether they show the landmark the
/// footprints, time and positions suggested. Read once for a landmark and its photos and kept, with the
/// model's name, what was sent, its answer as written and the confidence it gave, so every later
/// calculation applies it without asking again. It only adds evidence to a guess: it never makes a
/// visit or accepts one, and the owner's 맞아요 or 여기가 아니에요 always wins over it.
public struct LandmarkVisitCheck: Codable, Identifiable, Equatable, Sendable {
    public enum Shows: String, Codable, Sendable { case yes, no, unsure }
    public enum Status: String, Codable, Sendable { case answered, invalidAnswer, resultUnconfirmed }
    /// The same for the same trip, landmark and photos, so a new reading replaces the old one.
    public let id: UUID
    public let tripID: UUID
    public let landmarkKey: Int64
    public let landmarkName: String
    /// The photos sent, in the order sent.
    public let photoIDs: [UUID]
    public let status: Status
    public let shows: Shows
    /// How sure the model said it was, from 0 to 1, when it said. Never computed by the app.
    public let confidence: Double?
    public let model: String
    /// What was sent: how many previews and which question.
    public let input: String
    /// The model's answer exactly as it came.
    public let answer: String
    public let readAt: Date
    /// The version of the question it answered (`promptVersion`); nil for a reading kept before versions.
    public let prompt: Int?

    /// The question as it is asked now (3: a closed `LocalAIQuestion` with the photos' context). A reading
    /// of an older version from `oldestUsedVersion` on still counts until the stay is asked again, a few
    /// stays a run; one older than that is not used.
    public static let promptVersion = 3
    static let oldestUsedVersion = 2
    /// How sure a yes must be to raise a guess, and a no to demote one; below, it changes nothing.
    public static let raiseConfidence = 0.5, demoteConfidence = 0.7

    init(tripID: UUID, landmarkKey: Int64, landmarkName: String, photoIDs: [UUID], status: Status, shows: Shows,
         confidence: Double?, model: String, input: String, answer: String, readAt: Date = Date(), prompt: Int = promptVersion) {
        id = Self.id(tripID: tripID, landmarkKey: landmarkKey, photoIDs: photoIDs, prompt: prompt)
        self.tripID = tripID; self.landmarkKey = landmarkKey; self.landmarkName = landmarkName; self.photoIDs = photoIDs
        self.status = status; self.shows = shows; self.confidence = confidence; self.model = model; self.input = input
        self.answer = String(answer.prefix(2_000)); self.readAt = readAt; self.prompt = prompt
    }

    static func id(tripID: UUID, landmarkKey: Int64, photoIDs: [UUID], prompt: Int = promptVersion) -> UUID {
        (try? PhotoEvidenceIdentifier.make("landmark-check-v\(prompt):\(tripID.uuidString):\(landmarkKey):"
            + photoIDs.map(\.uuidString).sorted().joined(separator: ","))) ?? UUID()
    }

    /// What the reading does to the guess: true raises it, false demotes it, nil leaves it as it is
    /// (unsure, not sure enough, or no usable answer).
    public var verdict: Bool? {
        guard status == .answered, let confidence else { return nil }
        switch shows {
        case .yes: return confidence >= Self.raiseConfidence ? true : nil
        case .no: return confidence >= Self.demoteConfidence ? false : nil
        case .unsure: return nil
        }
    }

    /// Whether the reading is about a stay with these photos: most of the photos sent are among them.
    func covers(_ members: some Collection<UUID>) -> Bool {
        guard !photoIDs.isEmpty else { return false }
        let set = Set(members)
        return 2 * photoIDs.filter(set.contains).count > photoIDs.count
    }

    /// The reading of `key` about a stay with `members` that counts: the latest answer to the question as
    /// it is asked now, or else the latest answer to an older one still used (an ask under the current
    /// question whose answer was lost or unreadable never hides it), or else the latest kept.
    static func reading(of key: Int64, members: [UUID], in checks: [Self]) -> Self? {
        let usable = checks.filter { ($0.prompt ?? 0) >= oldestUsedVersion && $0.landmarkKey == key && $0.covers(members) }
        func latest(_ readings: [Self]) -> Self? {
            readings.max { $0.readAt != $1.readAt ? $0.readAt < $1.readAt : $0.id.uuidString < $1.id.uuidString }
        }
        let answered = usable.filter { $0.status == .answered }
        return latest(answered.filter(\.isCurrent)) ?? latest(answered) ?? latest(usable.filter(\.isCurrent)) ?? latest(usable)
    }
    /// Whether the stay was asked under the current question, whatever came back: then it is not asked again on its own.
    static func askedCurrently(_ key: Int64, members: [UUID], in checks: [Self]) -> Bool {
        checks.contains { $0.isCurrent && $0.landmarkKey == key && $0.covers(members) }
    }
    var isCurrent: Bool { prompt == Self.promptVersion }
}

/// What is asked of the model about one stay: the landmark's names and kind, its photos' previews and
/// what the app computed around each of them.
public enum LandmarkCheckQuestion {
    public static let task = "landmark.visit"
    /// The first photo's context; the others are described against it with `companionFields`.
    public static let fields: PhotoContext.Fields = [.time, .sun, .route]
    public static let companionFields: PhotoContext.Fields = [.time]

    /// Each label repeats its id, so the prompt reads "- yes: yes: …". The prompt version is pinned;
    /// change the wording only with a new `promptVersion`.
    static let choices = [
        LocalAIChoice(id: "yes", label: "yes: they show that place or a part of it (its building, grounds, interior or a sign with its name)"),
        LocalAIChoice(id: "no", label: "no: they clearly show a place that cannot be it or any part of it (another kind of place, the inside of a vehicle, a hotel room, a shop or cafe)"),
        LocalAIChoice(id: "unsure", label: "unsure: you cannot tell"),
    ]

    /// The landmark's kind in plain English words ("place of worship").
    static func kind(_ placeClass: OfflinePlaceClass) -> String { placeClass.words }

    /// The closed question about a stay's photos (`photos[0]` first). `contexts` go with the photos in
    /// their order; without them it is about the images alone.
    public static func question(names: OfflineNames, placeClass: OfflinePlaceClass, photos: [Data], contexts: [PhotoContext?] = [],
        fields: PhotoContext.Fields = fields, companionFields: PhotoContext.Fields = companionFields) -> LocalAIQuestion {
        var shown: [String] = []
        for name in [names.name, names.en, names.ko].compactMap({ $0 }) where !shown.contains(name) { shown.append(String(name.prefix(120))) }
        let name = shown.map { "\"\($0)\"" }.joined(separator: " / ")
        let images = photos.count == 1 ? "This photo was" : "These \(photos.count) photos were"
        return .init(task: task, version: LandmarkVisitCheck.promptVersion,
            question: "\(images) taken by a traveller during one stay. A map says they may have been at \(name), a \(kind(placeClass))."
                + " Do they show it? Look only at what the images show. A large site (a castle, palace, park, garden, monastery or square) includes its grounds, courtyards, gardens and paths.",
            choices: choices, context: contexts.first ?? nil, fields: fields, companions: Array(contexts.dropFirst()), companionFields: companionFields,
            images: photos, imageLine: photos.count > 1 ? "Images 1 to \(photos.count) are the stay's photos." : nil)
    }

    /// What a pick says; "none" is unsure.
    static func shows(_ verdict: LocalAIVerdict) -> LandmarkVisitCheck.Shows {
        verdict.choice.flatMap(LandmarkVisitCheck.Shows.init(rawValue:)) ?? .unsure
    }
}

extension LibrarySession {
    static let landmarkCheckKind = "landmarkVisitCheck"
    /// Photos sent for one stay.
    static let landmarkCheckPhotos = 3

    /// The readings kept for a trip.
    public func landmarkVisitChecks(tripID: UUID) throws -> [LandmarkVisitCheck] {
        try database.entities(Self.landmarkCheckKind, as: LandmarkVisitCheck.self).filter { $0.tripID == tripID }
    }

    func recordLandmarkVisitCheck(_ check: LandmarkVisitCheck) throws {
        try database.execute("DELETE FROM entities WHERE kind=? AND id=?", [.text(Self.landmarkCheckKind), .text(check.id.uuidString)])
        try database.insert(check, id: check.id, kind: Self.landmarkCheckKind)
    }

    /// The recogniser's vision answers, from the readings kept: nothing is asked here.
    func landmarkVision(tripID: UUID) throws -> LandmarkVisitRecognizer.Vision {
        let checks = try landmarkVisitChecks(tripID: tripID)
        return { candidate, members in LandmarkVisitCheck.reading(of: candidate.key, members: members, in: checks)?.verdict }
    }

    /// A stay the model has not read: its landmark and the photos to send.
    public struct LandmarkCheckRequest: Equatable, Sendable {
        public let candidate: RecallLandmarkCandidate
        public let photoIDs: [UUID]
        /// The stay is shown now (it is a visit); otherwise only a yes would show it.
        public let isShown: Bool
    }

    /// The stays of a trip's kept landmarks that a reading could change and none has read yet: every
    /// shown guess the owner has not answered, and every stay just short of showing. Shown guesses first.
    /// Nothing is asked; without kept landmarks, or for an older analysis on screen, there are none.
    public func landmarkVisitsToCheck(tripID: UUID, days: [DateInterval]) async throws -> [LandmarkCheckRequest] {
        guard let stays = try await landmarkStaysToCheck(tripID: tripID, days: days) else { return [] }
        return stays.stays.compactMap { stay in
            let chosen = stays.choose(stay.candidate, stay.members)
            return chosen.isEmpty ? nil : LandmarkCheckRequest(candidate: stay.candidate, photoIDs: chosen, isShown: stay.isShown)
        }
    }

    /// The stays `landmarkVisitsToCheck` asks about, with all their photos, and how to choose the photos
    /// to send for one (done a stay at a time, between two questions, since it reads previews). The two
    /// recognitions run off the library, which stays free for the owner's work meanwhile.
    private func landmarkStaysToCheck(tripID: UUID, days: [DateInterval], staleLimit: Int = 4) async throws
        -> (stays: [(candidate: RecallLandmarkCandidate, members: [UUID], isShown: Bool)], choose: (RecallLandmarkCandidate, [UUID]) -> [UUID])? {
        guard let kept = try landmarkCandidates(tripID: tripID), !kept.candidates.isEmpty else { return nil }
        let workspace = try tripWorkspace(tripID: tripID)
        guard !workspace.isHistorical else { return nil }
        var input = try landmarkEvidence(workspace, days: days)
        input.candidates = kept.candidates
        let checks = try landmarkVisitChecks(tripID: tripID)
        let answers = LandmarkVisitAnswer.effective(try landmarkVisitAnswers(tripID: tripID))
        let asked = AskedStays(), stale = AskedStays()
        let workers = routingWorkers
        let (found, ifSeen) = await Task.detached(priority: .utility) { [input] in
            // The two recognitions share nothing: with more than one worker the second runs beside the
            // first, each on half of them. Only the first records which stays were asked, in its own order.
            let width = workers > 1 ? max(1, workers / 2) : 1
            let second = ParallelWork.started(width: workers) {
                // The same, as if every stay not read yet were read as its landmark: a stay shown neither way
                // (a better-known place around it outranks it, or a better guess has its photos) is not asked.
                LandmarkVisitRecognizer.recognize(input, width: width) { candidate, members in
                    LandmarkVisitCheck.reading(of: candidate.key, members: members, in: checks)?.verdict ?? true
                }
            }
            let found = LandmarkVisitRecognizer.recognize(input, width: width) { candidate, members in
                if let check = LandmarkVisitCheck.reading(of: candidate.key, members: members, in: checks) {
                    if !LandmarkVisitCheck.askedCurrently(candidate.key, members: members, in: checks) { stale.add(candidate, members) }
                    return check.verdict
                }
                asked.add(candidate, members)
                return nil
            }
            return (found, second.join())
        }.value
        try Task.checkCancellation()
        func shows(_ visits: [LandmarkVisitRecognizer.Visit], _ key: Int64, _ members: [UUID]) -> Bool {
            visits.contains { $0.key == key && LandmarkVisitAnswer.jaccard($0.memberPhotoIDs, members) >= 0.5 }
        }
        let shown = try recallLandmarkVisits(tripID: tripID)?.visits ?? []
        let photos = Dictionary(workspace.photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Stays read under an older question are asked again after those never read, a few a run.
        let again = stale.all.prefix(staleLimit)
        let scenes = try photoScenes(ids: Set((asked.all + again).flatMap(\.1)))
        var stays: [(candidate: RecallLandmarkCandidate, members: [UUID], isShown: Bool)] = []
        for (candidate, members) in asked.all + again {
            // The owner named the place for these photos, or turned this landmark down for them: nothing a
            // model reads changes that.
            let settled = answers.contains { answer in
                guard LandmarkVisitAnswer.covers(answer.memberPhotoIDs, members) else { return false }
                if case .rejected = answer.decision { return answer.landmarkKey == candidate.key }
                return true
            }
            guard !settled, shows(found, candidate.key, members) || shows(ifSeen, candidate.key, members),
                  !stays.contains(where: { $0.candidate.key == candidate.key && LandmarkVisitAnswer.jaccard($0.members, members) > 0 }) else { continue }
            let isShown = shown.contains { $0.landmarkKey == candidate.key && LandmarkVisitAnswer.jaccard($0.memberPhotoIDs, members) >= 0.5 }
            stays.append((candidate, members, isShown))
        }
        let ordered = stays.filter(\.isShown) + stays.filter { !$0.isShown }
        return (ordered, { [self] candidate, members in
            Self.representativePhotos(members, of: candidate, photos: photos, scenes: scenes) { thumbnailData(for: $0) }
        })
    }

    /// Asks the local model about the stays `landmarkVisitsToCheck` finds, keeps each reading, and works
    /// the trip's visits out again with them (from the kept landmarks; the store is not needed). Stops
    /// when cancelled, keeping what was read. A request never sent is tried another time; one whose answer
    /// was lost or unreadable is kept as such and not sent again on its own. Three requests in a row not
    /// sent mean no model is running (or 사진 장면 읽기 was turned off); three answers lost in a row, that it stalled.
    /// Each question carries the photos' context over `contextDays` (the chronology's; empty: the trip's own).
    public func checkLandmarkVisits(tripID: UUID, days: [DateInterval], contextDays: [TripRecallDay] = [], ask: LocalAIAsker,
        progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> (read: Int, unanswered: Int, stalled: Bool) {
        guard let found = try await landmarkStaysToCheck(tripID: tripID, days: days) else { return (0, 0, false) }
        let stays = found.stays, choose = found.choose
        let source = stays.isEmpty ? nil : try localAIContextSource(workspace: tripWorkspace(tripID: tripID), days: contextDays, lookup: nil)
        var read = 0, unanswered = 0, notSentInARow = 0, lostInARow = 0, stalled = false
        for (index, stay) in stays.enumerated() {
            try Task.checkCancellation()
            progress?(index, stays.count)
            let request = LandmarkCheckRequest(candidate: stay.candidate, photoIDs: choose(stay.candidate, stay.members), isShown: stay.isShown)
            let images = request.photoIDs.compactMap { thumbnailData(for: $0) }
            guard !images.isEmpty, images.count == request.photoIDs.count else { continue }
            let question = LandmarkCheckQuestion.question(names: request.candidate.names, placeClass: request.candidate.placeClass, photos: images,
                contexts: request.photoIDs.map { source?.context($0, fields: LandmarkCheckQuestion.fields.union(LandmarkCheckQuestion.companionFields)) })
            let answer = await ask(question)
            let input = question.inputSummary.summary + " v\(question.version)\n" + question.prompt
            try Task.checkCancellation()
            if case .answerLost = answer { lostInARow += 1 } else { lostInARow = 0 }
            if case .notSent = answer { notSentInARow += 1 } else { notSentInARow = 0 }
            func keep(_ status: LandmarkVisitCheck.Status, _ shows: LandmarkVisitCheck.Shows, _ confidence: Double?, _ model: String, _ raw: String) throws {
                try recordLandmarkVisitCheck(.init(tripID: tripID, landmarkKey: request.candidate.key, landmarkName: request.candidate.title,
                    photoIDs: request.photoIDs, status: status, shows: shows, confidence: confidence, model: model, input: input, answer: raw))
            }
            switch answer {
            case .answered(let verdict):
                try keep(.answered, LandmarkCheckQuestion.shows(verdict), verdict.confidence, verdict.model, verdict.raw); read += 1
            case .notSent:
                break
            case .answerLost(let model):
                try keep(.resultUnconfirmed, .unsure, nil, model, ""); unanswered += 1
            case .invalid(let raw, let model):
                try keep(.invalidAnswer, .unsure, nil, model, raw); unanswered += 1
            }
            if notSentInARow >= 3 { break }
            if lostInARow >= Self.lostAnswerLimit { stalled = true; break }
        }
        progress?(stays.count, stays.count)
        if read > 0 { try recognizeLandmarkVisits(tripID: tripID, places: nil, days: days) }
        return (read, unanswered, stalled)
    }

    /// Up to three photos of a stay that show it best: taken outdoors (indoors for a museum, a church or
    /// another building one goes into), close to or inside the landmark, sharp, and not seconds apart.
    /// Deterministic: the same photos and previews give the same choice.
    static func representativePhotos(_ members: [UUID], of candidate: RecallLandmarkCandidate, photos: [UUID: TripPhotoMoment],
                                     scenes: [UUID: String], width: Int = RoutingTuning.workers, preview: (UUID) -> Data?) -> [UUID] {
        let shape = LandmarkVisitRecognizer.Shape(candidate)
        let indoors = LandmarkVisitRecognizer.Shape.isIndoor(candidate.placeClass)
        func setting(_ id: UUID) -> Double {
            switch scenes[id] {
            case "street", "nature", "water", "other": indoors ? 0.7 : 1
            case "indoor": indoors ? 1 : 0.3
            case nil: 0.6
            default: 0 // a car, a train, a plane, an airport
            }
        }
        func closeness(_ id: UUID) -> Double {
            guard let coordinate = photos[id]?.coordinate else { return 0 }
            return 1 / (1 + shape.distance(E7Point(latitude: coordinate.latitude, longitude: coordinate.longitude)) / 50)
        }
        let timed = members.filter { photos[$0]?.time != nil }
        // The best placed twelve by scene and distance; sharpness only among those.
        let first = timed.map { ($0, setting($0) + 0.7 * closeness($0)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.uuidString < $1.0.uuidString }.prefix(12)
        // The previews are read here, in order; each one's sharpness is a function of its bytes alone, so
        // they are measured side by side (one at a time when there are only a few).
        let previews = first.map { preview($0.0) }
        let measured = ParallelWork.mapInOrder(previews, width: previews.count < 4 ? 1 : width) { $0.flatMap(Self.sharpness) ?? 0 }
        let sharpness = Dictionary(zip(first.map(\.0), measured).map { ($0, $1) }, uniquingKeysWith: { a, _ in a })
        let order = sharpness.values.sorted()
        func sharpRank(_ id: UUID) -> Double {
            guard order.count > 1, let value = sharpness[id] else { return 0.5 }
            return Double(order.firstIndex(of: value) ?? 0) / Double(order.count - 1)
        }
        let ranked = first.map { ($0.0, $0.1 + 0.5 * sharpRank($0.0)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.uuidString < $1.0.uuidString }.map(\.0)
        var chosen: [UUID] = []
        for id in ranked where chosen.count < landmarkCheckPhotos {
            guard let time = photos[id]?.time else { continue }
            if chosen.contains(where: { abs((photos[$0]?.time ?? time).timeIntervalSince(time)) < 60 }) { continue }
            chosen.append(id)
        }
        for id in ranked where chosen.count < landmarkCheckPhotos && !chosen.contains(id) { chosen.append(id) }
        return chosen
    }

    /// How sharp a preview is: the variance of its Laplacian at 128 pixels across. Higher is sharper.
    static func sharpness(_ data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 128, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        let width = image.width, height = image.height
        guard width >= 3, height >= 3 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var sum = 0.0, squares = 0.0, count = 0.0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let value = 4 * Double(pixels[i]) - Double(pixels[i - 1]) - Double(pixels[i + 1]) - Double(pixels[i - width]) - Double(pixels[i + width])
                sum += value; squares += value * value; count += 1
            }
        }
        let mean = sum / count
        return squares / count - mean * mean
    }
}

/// The stays the recogniser asked about while no reading answered them, in the order it asked.
private final class AskedStays: @unchecked Sendable {
    private let lock = NSLock()
    private var stays: [(RecallLandmarkCandidate, [UUID])] = []
    func add(_ candidate: RecallLandmarkCandidate, _ members: [UUID]) { lock.withLock { stays.append((candidate, members)) } }
    var all: [(RecallLandmarkCandidate, [UUID])] { lock.withLock { stays } }
}
