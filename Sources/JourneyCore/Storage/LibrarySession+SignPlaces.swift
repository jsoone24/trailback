import Foundation
import Crypto

/// The text in a photo without a trusted position (no GPS, or a reading the app set aside), read on
/// this Mac, and the place of the offline store it names within reach of the photos around it. It is
/// an inferred suggestion: nothing is placed until the owner accepts it, and an accepted one is the
/// owner's place (a manual anchor), drawn as such.
public struct SignPlaceReading: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        public let text: String
        public let confidence: Double
        public init(text: String, confidence: Double) { self.text = text; self.confidence = confidence }
    }
    /// Raised when a change of the rules should read the photos again.
    public static let ruleVersion = 3
    public static let ocrInput = "보관함 미리보기 1장 · Apple Vision 글자 인식(이 Mac)"
    public let photoID: UUID
    public let version: Int
    public let readAt: Date
    /// The recogniser and its settings (`NativeOCRConfiguration.fingerprint`), and what it read.
    public let ocrEngine: String
    public let ocrInput: String
    public let lines: [Line]
    /// The local model's pick of the place-like words, when the text alone matched nothing.
    public var pick: SignPhrasePick? = nil
    /// The model was asked and its answer was lost or unreadable ("결과 미확인", "응답 형식 오류"): not asked again on its own.
    public var modelOutcome: String? = nil
    public var modelOutcomeRaw: String? = nil
    /// What the model was sent when it was asked: the question's summary and version (`LocalAIInput.summary`)
    /// and the lines exactly as they went.
    public var modelInput: String? = nil
    public var modelLines: [String]? = nil
    public var match: SignPlaceMatch? = nil
    /// "text" when the recognised words matched by themselves, "model" when the model's pick did.
    public var matchedBy: String? = nil
    /// The sign is a hotel's (or another lodging's): the block-place work may let it serve the stay.
    public var lodging = false

    /// The text of a phone or computer screen (a clock and a signal level at the top): it shows
    /// pages, maps and bookings of anywhere, not where the photo was taken.
    public var showsScreen: Bool {
        let texts = lines.map(\.text)
        let clock = texts.contains { $0.range(of: #"^\d{1,2}:\d{2}"#, options: .regularExpression) != nil }
        let signal = texts.contains { $0.range(of: #"(^|\W)([345]G|LTE)(\W|$)"#, options: .regularExpression) != nil }
        return clock && signal
    }

    /// The lines a place is looked for in: those the recogniser was fairly sure of, not a timetable's.
    public var signLines: [Line] { lines.filter { $0.confidence >= 0.3 && !SignPlaceText.isTimetable($0.text) } }

    /// At least one such line with three letters or more, not on a screen.
    public var hasUsableText: Bool {
        !showsScreen && signLines.contains { SignPlaceText.compact($0.text).unicodeScalars.filter(CharacterSet.letters.contains).count >= 3 }
    }

    /// A screenshot or screen recording: no camera named, and a screen's tall shape or a PNG file.
    /// Not read at all: what it shows is not where it was made.
    public static func isScreenCapture(_ record: PhotoRecord) -> Bool {
        let metadata = record.metadata
        guard (metadata.camera ?? "").isEmpty else { return false }
        let long = Double(max(metadata.width, metadata.height)), short = Double(max(1, min(metadata.width, metadata.height)))
        return long / short >= 1.95 || record.relativePath.lowercased().hasSuffix(".png")
    }

    /// The recogniser's languages: Latin-script ones first, then Korean and Japanese; not chosen by trip.
    static let languages = ["en-US", "fr-FR", "it-IT", "de-DE", "es-ES", "pt-BR", "ko-KR", "ja-JP"]

    /// Reads a thumbnail's text with Apple Vision on this Mac (`NativeOCRRecognizer`); nil when it cannot.
    public static func recognize(_ image: Data) async -> (engine: String, lines: [Line])? {
        // Vision reads all eight; another engine reads the ones it has data for (Korean and English at least), and the
        // sign is read in those rather than not at all.
        let supported = Set(NativeOCRRecognizer.supportedLanguages())
        let readable = languages.filter(supported.contains)
        // `TRAILBACK_TRACE_OCR=1` says on standard error why a photo was not read (no engine, no language, an error).
        func trace(_ text: @autoclosure () -> String) {
            guard ProcessInfo.processInfo.environment["TRAILBACK_TRACE_OCR"] != nil else { return }
            FileHandle.standardError.write(Data(("ocr: " + text() + "\n").utf8))
        }
        guard !readable.isEmpty else { trace("no wanted language among \(supported.sorted())"); return nil }
        guard let base = try? NativeOCRRecognizer.currentConfiguration(),
              let configuration = try? NativeOCRConfiguration(revision: base.revision, languages: readable) else { trace("no configuration"); return nil }
        let reading: NativeOCRReading
        do { reading = try await NativeOCRRecognizer.recognize(image, configuration: configuration) }
        catch { trace("recognize failed: \(error)"); return nil }
        guard reading.failure == nil else { trace("reading failed: \(String(describing: reading.failure))"); return nil }
        trace("\(reading.observations.count) lines in \(configuration.languages.joined(separator: ","))")
        let engine = "apple-vision VNRecognizeTextRequest r\(configuration.revision) \(configuration.languages.joined(separator: ",")) \(configuration.fingerprint.prefix(12))"
        return (engine, reading.observations.sorted { $0.order < $1.order }.map { Line(text: $0.text, confidence: $0.confidence) })
    }
}

/// The owner's answer to a sign suggestion. Kept, never changed: a later answer is a new record, and
/// the latest one stands (`reopened` is a dismissal undone: the suggestion is offered again).
public struct SignPlaceDecision: Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Sendable { case accepted, dismissed, reopened }
    public let photoID: UUID
    /// The store key of the place answered about; a different place suggested later is asked again.
    public let placeKey: Int64
    public let decision: Decision
    public let decidedAt: Date
}

/// A suggestion shown in the photo's place line: "간판 글자로 추정: <name>".
public struct SignPlaceSuggestion: Equatable, Sendable {
    public let photoID: UUID
    public let match: SignPlaceMatch
    public let reading: SignPlaceReading
    /// The photos without a trusted position taken around it without a break of more than 30 minutes,
    /// at most two hours from it (the sign photo included): for a lodging's sign, the stay it may serve.
    /// Never placed on its own.
    public let block: [UUID]
    public var label: String { String(localized: "간판 글자로 추정: \(String(describing: match.name))") }
    public var reason: String {
        String(localized: "간판 글자로 추정 · 사진 속 글자 “\(String(describing: match.phrase.prefix(80)))” · 오프라인 지도의 ‘\(String(describing: match.name))’")
            + (reading.matchedBy == "model" ? String(localized: " · \(String(describing: reading.pick?.model ?? String(localized: "로컬 모델")))이 글자에서 장소 이름을 고름") : "")
    }
}

/// What one run did, for the measurement and the status line, and where the next run of the same
/// job goes on from.
public struct SignPlaceRun: Equatable, Sendable {
    public var read = 0, withText = 0, suggested = 0, modelCalls = 0, modelAnswered = 0
    /// The run stopped at `batch` photos; the rest are read by the next one, from `next`.
    public var remaining = false
    public var next = 0
    /// Model answers lost in a row up to the end of the run, carried into the next run of the job.
    public var lostInARow = 0
    /// The local model is not running or stopped answering: the job's later runs do not ask it.
    public var modelStopped = false
    /// The run read or asked something, or found the model gone.
    public var progressed = false
    /// The model lost `lostAnswerLimit` answers in a row: it is stalled.
    public var stalled: Bool { lostInARow >= LibrarySession.lostAnswerLimit }
    /// Whether the job goes on with another run: photos are left, and this run did something.
    /// Otherwise (switched off, recognition unavailable) the rest waits for another open of the trip.
    public var continues: Bool { remaining && progressed }
}

/// The trip's photos without a trusted position, each with where it can have been, in time order.
/// Made once for a background job, whose runs go through it a batch at a time.
public struct SignPlacePlan: Sendable {
    struct Target: Sendable { let id: UUID; let area: SignPlaceArea?; let time: Date }
    public let tripID: UUID
    let targets: [Target]
    /// The photos whose positions are left out of the questions' context: every one without a trusted position.
    var untrusted: Set<UUID> = []
    public var count: Int { targets.count }
    /// Photos whose preview is not made yet (just added, or still being written): their text cannot be read until it is.
    public func withoutPreview(in session: LibrarySession) -> Int { targets.filter { session.thumbnailData(for: $0.id) == nil }.count }
}

extension LibrarySession {
    static let signPlaceReadingKind = "signPlaceReading"
    static let signPlaceDecisionKind = "signPlaceDecision"

    /// The readings of these photos (by their records' own ids), or of every photo.
    public func signPlaceReadings(ids: Set<UUID>? = nil) throws -> [UUID: SignPlaceReading] {
        let readings = try ids.map { try database.records(Self.signPlaceReadingKind, ids: $0.map(Self.signPlaceReadingID), as: SignPlaceReading.self) }
            ?? database.entities(Self.signPlaceReadingKind, as: SignPlaceReading.self)
        return Dictionary(readings.map { ($0.photoID, $0) }, uniquingKeysWith: { _, last in last })
    }

    /// One machine reading per photo: a later one replaces it. The owner's answers are kept apart.
    /// A batch's readings are written together. Nothing kept by `cacheStamp()` (a trip's workspace,
    /// the location records) is made from these rows, so writing them leaves those reads standing.
    func recordSignPlaceReadings(_ readings: [SignPlaceReading]) throws {
        guard !readings.isEmpty else { return }
        try database.execute("BEGIN IMMEDIATE")
        do {
            for reading in readings {
                let id = Self.signPlaceReadingID(reading.photoID)
                try database.execute("DELETE FROM entities WHERE kind=? AND id=?", [.text(Self.signPlaceReadingKind), .text(id.uuidString)], appendOnly: true)
                try database.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)",
                    [.text(id.uuidString), .text(Self.signPlaceReadingKind), .data(try JSONEncoder().encode(reading))], appendOnly: true)
            }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    /// Entity ids are unique across kinds (a photo's scene has the photo's own id): one derived per photo.
    static func signPlaceReadingID(_ photoID: UUID) -> UUID {
        if let known = SignReadingIDs.lookup(photoID) { return known }
        // The id is the digest's first 16 bytes (its first 32 hex digits, grouped 8-4-4-4-12, are those bytes as a UUID's text).
        // Read from the bytes: the text round trip cost 5.6 µs a photo (0.2 s for the 37,000 of a large library, the first time).
        let bytes = Array(SHA256.hash(data: Data("signPlaceReading|\(photoID.uuidString)".utf8)).prefix(16))
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        SignReadingIDs.remember(photoID, id)
        return id
    }
    /// The derived ids, kept: a day's answer asks for one per photo each time, and a photo's id never changes.
    private final class SignReadingIDs: @unchecked Sendable {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var ids: [UUID: UUID] = [:]
        static func lookup(_ photoID: UUID) -> UUID? { lock.lock(); defer { lock.unlock() }; return ids[photoID] }
        static func remember(_ photoID: UUID, _ id: UUID) {
            lock.lock(); defer { lock.unlock() }
            if ids.count >= 200_000 { ids.removeAll(keepingCapacity: true) }
            ids[photoID] = id
        }
    }

    public func signPlaceDecisions() throws -> [SignPlaceDecision] {
        try database.entities(Self.signPlaceDecisionKind, as: SignPlaceDecision.self).sorted { $0.decidedAt < $1.decidedAt }
    }

    /// Which of the trip's photos the app trusts a position for, and where. The owner's places, the
    /// estimates the owner confirmed and the recorded positions the app kept are trusted; a photo the
    /// owner hid is neither trusted nor asked about; the rest (no position, or one the app set aside) is not.
    struct SignPlaceTrust {
        let ordered: [TripPhotoMoment]
        let untrusted: Set<UUID>
        let trusted: [(time: Date, coordinate: GeoCoordinate)]
        let estimates: [UUID: GeoCoordinate]
        let records: [UUID: PhotoRecord]
    }
    func signPlaceTrust(tripID: UUID) throws -> SignPlaceTrust {
        let workspace = try tripWorkspace(tripID: tripID)
        let records = Dictionary(try database.photoRecords(ids: workspace.photos.map(\.id)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let choices = try photoPlacementChoices(tripID: tripID)
        let kept = Set(choices.filter { $0.value == .recorded }.keys)
        let estimates = PhotoFixFusion.anchoredPlacements(workspace.photos, trusted: kept) { records[$0]?.metadata }.mapValues(\.coordinate)
        var trusted: [(time: Date, coordinate: GeoCoordinate)] = [], untrusted = Set<UUID>()
        let ordered = workspace.photos.filter { $0.time != nil }.sorted { $0.time! < $1.time! }
        for photo in ordered {
            let time = photo.time!
            if photo.locationBasis == .humanAnchor, let coordinate = photo.coordinate { trusted.append((time, coordinate)); continue }
            switch choices[photo.id] {
            case .hidden: continue
            case .confirmed:
                // The owner's decided place: it bounds the photos around it and is not asked about.
                if let coordinate = estimates[photo.id] ?? photo.coordinate, !coordinate.isNullIsland { trusted.append((time, coordinate)) }
                continue
            default: break
            }
            if let coordinate = photo.coordinate, !coordinate.isNullIsland, estimates[photo.id] == nil { trusted.append((time, coordinate)); continue }
            untrusted.insert(photo.id)
        }
        return SignPlaceTrust(ordered: ordered, untrusted: untrusted, trusted: trusted, estimates: estimates, records: records)
    }

    /// The photos a background job reads, made once for the job.
    public func signPlacePlan(tripID: UUID) throws -> SignPlacePlan {
        let trust = try signPlaceTrust(tripID: tripID)
        // A photo the scene reading put in a flying aircraft shows the cabin's screens and tickets, not a place.
        let flying = Set(try database.records("photoScene", ids: Array(trust.untrusted), as: PhotoScene.self)
            .filter { $0.setting == "aircraft_cabin_in_flight" }.map(\.photoID))
        let targets = trust.ordered.compactMap { photo -> SignPlacePlan.Target? in
            guard trust.untrusted.contains(photo.id), let time = photo.time, let record = trust.records[photo.id],
                  !SignPlaceReading.isScreenCapture(record), !flying.contains(photo.id) else { return nil }
            return .init(id: photo.id, area: SignPlaceArea.around(time, trusted: trust.trusted, estimate: trust.estimates[photo.id]), time: time)
        }
        return SignPlacePlan(tripID: tripID, targets: targets, untrusted: trust.untrusted)
    }

    /// One run over the whole trip, from a plan made now: for a single pass and for the tests.
    @discardableResult public func readSignPlaces(tripID: UUID, ocr: @escaping @Sendable (UUID, Data) async -> (engine: String, lines: [SignPlaceReading.Line])?,
        pick: LocalAIAsker?, days: [TripRecallDay] = [], places: OfflinePlaceStore? = nil, candidates: @Sendable (E7Box) throws -> [SignPlaceCandidate],
        batch: Int = .max, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> SignPlaceRun {
        try await readSignPlaces(plan: try signPlacePlan(tripID: tripID), ocr: ocr, pick: pick, days: days, places: places, candidates: candidates,
            batch: batch, progress: progress)
    }

    /// Reads the sign text of the plan's photos not read under the current rules, from where the
    /// `previous` run of the job stopped, and matches it. `ocr` reads one thumbnail on this Mac (nil:
    /// no reading, tried another time); `pick` asks the local model to choose the place-like words
    /// when the text alone matched nothing (nil: not asked, as when local AI is off); `candidates`
    /// answers from the offline place store. `batch` counts recognitions and model questions only.
    /// A model answer that was lost or unreadable is kept as such and not asked again on its own;
    /// after `lostAnswerLimit` lost in a row, or three times not running, the job asks it no more.
    @discardableResult public func readSignPlaces(plan: SignPlacePlan, ocr: @escaping @Sendable (UUID, Data) async -> (engine: String, lines: [SignPlaceReading.Line])?,
        pick: LocalAIAsker?, days: [TripRecallDay] = [], places: OfflinePlaceStore? = nil, candidates: @Sendable (E7Box) throws -> [SignPlaceCandidate],
        batch: Int = .max, after previous: SignPlaceRun? = nil, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> SignPlaceRun {
        var run = SignPlaceRun()
        // What the questions carry about each photo, made at the first question of the run.
        var contextSource: LocalAIContextSource?
        func context(_ id: UUID) -> PhotoContext? {
            if contextSource == nil, let workspace = try? tripWorkspace(tripID: plan.tripID) {
                contextSource = try? localAIContextSource(workspace: workspace, days: days, places: places)
            }
            return contextSource?.context(id, fields: LocalSignPhrasePicker.fields, hiding: plan.untrusted)
        }
        run.next = previous?.next ?? 0; run.lostInARow = previous?.lostInARow ?? 0; run.modelStopped = previous?.modelStopped ?? false
        var notRunning = 0, worked = 0, pending: [SignPlaceReading] = []
        // The next photos to recognise are read side by side, up to one a core, while this one is matched
        // and asked about; each is taken in turn below, as one at a time gives. Within the batch only.
        typealias Recognized = (engine: String, lines: [SignPlaceReading.Line])?
        var ahead: [Int: Task<Recognized, Never>] = [:], lookedAhead = run.next
        defer { for task in ahead.values { task.cancel() } }
        func needsReading(_ index: Int) throws -> Bool {
            let saved = try database.records(Self.signPlaceReadingKind, ids: [Self.signPlaceReadingID(plan.targets[index].id)], as: SignPlaceReading.self).first
            return saved?.version != SignPlaceReading.ruleVersion
        }
        func readAhead() throws {
            lookedAhead = max(lookedAhead, run.next)
            while ahead.count < RoutingTuning.workers, worked + ahead.count < batch, lookedAhead < plan.targets.count {
                let index = lookedAhead
                lookedAhead += 1
                guard try needsReading(index), let data = thumbnailData(for: plan.targets[index].id) else { continue }
                let id = plan.targets[index].id
                ahead[index] = Task.detached(priority: .userInitiated) { await ocr(id, data) }
            }
        }
        do {
            while run.next < plan.targets.count {
                try Task.checkCancellation()
                if worked >= batch { run.remaining = true; break }
                let target = plan.targets[run.next]
                progress?(run.next, plan.targets.count)
                run.next += 1
                let saved = try database.records(Self.signPlaceReadingKind, ids: [Self.signPlaceReadingID(target.id)], as: SignPlaceReading.self).first
                var reading: SignPlaceReading
                if let saved, saved.version == SignPlaceReading.ruleVersion {
                    // Read before: only the model is left, where it can still help (text, an area, no answer yet).
                    guard saved.match == nil, saved.pick == nil, saved.modelOutcome == nil, saved.hasUsableText, target.area != nil,
                          pick != nil, !run.modelStopped else { continue }
                    reading = saved
                } else {
                    let recognized: Recognized
                    if let task = ahead.removeValue(forKey: run.next - 1) {
                        worked += 1
                        try readAhead()
                        recognized = await task.value
                    } else {
                        guard let data = thumbnailData(for: target.id) else { continue }
                        worked += 1
                        try readAhead()
                        recognized = await ocr(target.id, data)
                    }
                    guard let read = recognized else { continue }
                    try Task.checkCancellation()
                    reading = SignPlaceReading(photoID: target.id, version: SignPlaceReading.ruleVersion, readAt: Date(), ocrEngine: read.engine,
                        ocrInput: SignPlaceReading.ocrInput, lines: Array(read.lines.prefix(60)))
                    reading.lodging = reading.signLines.contains { SignPlaceText.isLodging($0.text) }
                    run.read += 1; run.progressed = true
                    if let area = target.area, reading.hasUsableText {
                        let phrases = SignPlaceMatcher.phrases(reading.lines.map { ($0.text, $0.confidence) })
                        let tags = reading.lines.flatMap { SignPlaceText.hashtags($0.text) }
                        if let match = SignPlaceMatcher.match(phrases: phrases, hashtags: tags, candidates: try candidates(area.box), area: area) {
                            reading.match = match; reading.matchedBy = "text"
                        }
                    }
                }
                if reading.hasUsableText { run.withText += 1 }
                // The model only when the text alone named nothing; it picks words, the store places them.
                if reading.match == nil, reading.hasUsableText, let area = target.area, let pick, !run.modelStopped {
                    if saved?.version == SignPlaceReading.ruleVersion { worked += 1 }
                    let lines = reading.signLines.map(\.text)
                    let question = LocalSignPhrasePicker.question(lines: lines, context: context(target.id))
                    let answer = await pick(question)
                    if case .notSent = answer {
                        // No model running, or switched off: nothing is kept as asked.
                        notRunning += 1
                        if notRunning >= 3 { run.modelStopped = true; run.progressed = true }
                    } else {
                        run.modelCalls += 1; run.progressed = true; notRunning = 0
                        reading.modelInput = question.inputSummary.summary + " v\(question.version)"
                        reading.modelLines = question.choices.map(\.label)
                        if case .answerLost = answer { run.lostInARow += 1 } else { run.lostInARow = 0 }
                        // Answers lost again and again: the model is stalled, and the job asks it no more.
                        if run.stalled { run.modelStopped = true }
                    }
                    switch answer {
                    case .answered(let verdict):
                        let picked = LocalSignPhrasePicker.pick(verdict, question: question)
                        run.modelAnswered += 1
                        reading.pick = picked
                        reading.lodging = reading.lodging || picked.phrases.contains { $0.kind == "hotel" }
                        let texts = picked.phrases.map(\.text)
                        // A town the model calls the place is still only a word on a sign: settlements need a hashtag.
                        let tags = texts.flatMap(SignPlaceText.hashtags)
                        if !texts.isEmpty, let match = SignPlaceMatcher.match(phrases: texts, hashtags: tags, candidates: try candidates(area.box), area: area, fuzzy: true) {
                            reading.match = match; reading.matchedBy = "model"
                        }
                    case .notSent: break
                    case .answerLost(let model):
                        reading.modelOutcome = "결과 미확인"; reading.modelOutcomeRaw = model
                    case .invalid(let raw, let model):
                        reading.modelOutcome = "응답 형식 오류"; reading.modelOutcomeRaw = String((model + "\n" + raw).prefix(2_000))
                    }
                    try Task.checkCancellation()
                }
                if reading.match != nil { run.suggested += 1 }
                if reading != saved { pending.append(reading) }
            }
        } catch {
            // What was read before the stop is kept.
            try? recordSignPlaceReadings(pending)
            throw error
        }
        try recordSignPlaceReadings(pending)
        if !run.remaining { progress?(plan.targets.count, plan.targets.count) }
        return run
    }

    /// The suggestions to show in the trip: a matched reading the owner has not answered for that place,
    /// of a photo the app does not trust a position for (not placed by the owner since).
    public func signPlaceSuggestions(tripID: UUID) throws -> [UUID: SignPlaceSuggestion] {
        // Most trips hold no matched reading: then nothing more is read.
        var trace = SnapshotStepTrace("sign suggestions")
        let photoIDs = Array(Set(try tripWorkspace(tripID: tripID).photos.map(\.id)))
        trace.step("workspace")
        // Each reading's id is a digest of its photo's: worked out side by side, in the same order.
        let readingIDs = try ParallelWork.orderedMap(Database.decodingParts(photoIDs.count, perPart: 256), observesTask: false) { range in
            photoIDs[range].map(Self.signPlaceReadingID)
        }.flatMap { $0 }
        trace.step("reading ids")
        let matched = Dictionary(try database.records(Self.signPlaceReadingKind, ids: readingIDs, having: "match", as: SignPlaceReading.self)
            .filter { $0.match != nil && $0.version == SignPlaceReading.ruleVersion }.map { ($0.photoID, $0) }, uniquingKeysWith: { _, last in last })
        trace.step("matched readings \(matched.count)")
        guard !matched.isEmpty else { return [:] }
        let trust = try signPlaceTrust(tripID: tripID)
        trace.step("trust")
        // The latest answer about each photo and place stands (decisions come oldest first).
        var latest: [String: SignPlaceDecision.Decision] = [:]
        for decision in try signPlaceDecisions() { latest["\(decision.photoID)|\(decision.placeKey)"] = decision.decision }
        let answered = Set(latest.filter { $0.value != .reopened }.keys)
        var result: [UUID: SignPlaceSuggestion] = [:]
        for (id, reading) in matched where trust.untrusted.contains(id) {
            guard let match = reading.match, !answered.contains("\(id)|\(match.key)") else { continue }
            result[id] = SignPlaceSuggestion(photoID: id, match: match, reading: reading,
                block: Self.signPlaceBlock(around: id, ordered: trust.ordered, untrusted: trust.untrusted))
        }
        return result
    }

    /// Where the photos without a position of their own stand by the place their text names: a suggestion
    /// (`signPlaceSuggestions`, so never one the owner answered or a photo the owner placed) whose sign the
    /// recogniser's text itself matched (not the model's pick) to a station, sight or airport no larger than
    /// `signPlacementMeters`, and not a lodging's (a hotel's name is on its rooms and its receipts alike).
    /// The map shows them as estimates; [×] on the suggestion takes the place away.
    public func signPlacements(tripID: UUID) throws -> [UUID: GeoCoordinate] {
        let suggestions = try signPlaceSuggestions(tripID: tripID)
        guard !suggestions.isEmpty else { return [:] }
        var result: [UUID: GeoCoordinate] = [:]
        for (id, suggestion) in suggestions where suggestion.reading.matchedBy == "text" && !suggestion.reading.lodging
            && suggestion.match.radiusMeters <= Self.signPlacementMeters {
            guard let photo = try database.photo(id: id), photo.metadata.latitude == nil, let place = suggestion.match.coordinate else { continue }
            result[id] = place
        }
        return result
    }

    /// The largest place a sign stands a photo at by itself: a station or a sight, not a park or a city.
    static let signPlacementMeters = 300.0

    /// The untrusted photos taken just before and after `id` with no break over `gap` and no farther
    /// than `span` from it, in time order. `ordered` holds the photos with a time, in time order; a
    /// trusted photo (the owner's, or confirmed) ends the block.
    static func signPlaceBlock(around id: UUID, ordered: [TripPhotoMoment], untrusted: Set<UUID>, gap: TimeInterval = 30 * 60,
        span: TimeInterval = 2 * 3600) -> [UUID] {
        guard let index = ordered.firstIndex(where: { $0.id == id }), let time = ordered[index].time else { return [id] }
        func joins(_ a: Int, _ b: Int) -> Bool {
            guard untrusted.contains(ordered[b].id), let first = ordered[a].time, let second = ordered[b].time else { return false }
            return abs(second.timeIntervalSince(first)) <= gap && abs(second.timeIntervalSince(time)) <= span
        }
        var low = index, high = index
        while low > 0, joins(low, low - 1) { low -= 1 }
        while high + 1 < ordered.count, joins(high, high + 1) { high += 1 }
        return ordered[low...high].map(\.id)
    }

    /// The owner takes the suggestion: the photos (the sign photo, or the block the owner chose) get
    /// the place as their own anchor, as 위치 고치기 would save it, and the answer is kept.
    @discardableResult public func acceptSignPlace(_ suggestion: SignPlaceSuggestion, photoIDs: [UUID]? = nil) throws -> [PhotoLocationRevision] {
        let ids = photoIDs ?? [suggestion.photoID]
        let state = try temporalSnapshot()
        let saved = try setPhotoPlaceAnchors(ids.map { ($0, state.locationRevision(for: $0)?.id) }, placeName: suggestion.match.name,
            coordinate: suggestion.match.coordinate, radiusMeters: suggestion.match.radiusMeters, reason: suggestion.reason)
        try recordSignPlaceDecision(photoID: suggestion.photoID, placeKey: suggestion.match.key, .accepted)
        return saved
    }

    public func dismissSignPlace(_ suggestion: SignPlaceSuggestion) throws {
        try recordSignPlaceDecision(photoID: suggestion.photoID, placeKey: suggestion.match.key, .dismissed)
    }

    /// A dismissal undone: the suggestion is offered again.
    public func reopenSignPlace(_ suggestion: SignPlaceSuggestion) throws {
        try recordSignPlaceDecision(photoID: suggestion.photoID, placeKey: suggestion.match.key, .reopened)
    }

    /// The suggestion as the photos' own place, as `acceptSignPlace` saves it, for a caller that writes
    /// it through `setPhotoPlaces` (one undoable step). Nothing is written here and no answer is kept:
    /// a placed photo is trusted and is not offered the suggestion again until its place is undone.
    public func signPlaceSettings(_ suggestion: SignPlaceSuggestion, photoIDs: [UUID]? = nil) throws -> [UUID: PhotoPlaceSetting] {
        var places: [UUID: PhotoPlaceSetting] = [:]
        for id in photoIDs ?? [suggestion.photoID] {
            guard let photo = try database.photo(id: id) else { throw LibraryError.temporal(String(localized: "사진을 찾을 수 없습니다.")) }
            places[id] = PhotoPlaceSetting(anchor: try ManualPhotoAnchor(placeName: suggestion.match.name, coordinate: suggestion.match.coordinate,
                radiusMeters: suggestion.match.radiusMeters, reason: suggestion.reason, originalSHA256: photo.contentDigest))
        }
        return places
    }

    func recordSignPlaceDecision(photoID: UUID, placeKey: Int64, _ decision: SignPlaceDecision.Decision) throws {
        try database.insert(SignPlaceDecision(photoID: photoID, placeKey: placeKey, decision: decision, decidedAt: Date()), id: UUID(), kind: Self.signPlaceDecisionKind)
    }
}

extension Database {
    /// The records of one kind with these ids, through the key; one that cannot be read is left out
    /// (a machine reading is made again).
    /// `having`: only those whose payload holds this field (not null), left out before decoding.
    func records<T: Decodable>(_ kind: String, ids: [UUID], having field: String? = nil, as type: T.Type) throws -> [T] {
        guard !ids.isEmpty else { return [] }
        let list = String(decoding: try JSONEncoder().encode(ids.map(\.uuidString)), as: UTF8.self)
        let decoder = JSONDecoder()
        let filter = field.map { " AND json_extract(CAST(payload AS TEXT), '$.\($0)') IS NOT NULL" } ?? ""
        // Through the key, not the kind's index (a kind can hold tens of thousands of rows).
        return try rows("SELECT payload FROM entities WHERE id IN (SELECT value FROM json_each(?)) AND +kind=?" + filter, [.text(list), .text(kind)])
            .compactMap { try? Self.decodeRow(T.self, with: decoder, $0) }
    }
    /// The photo records with these ids, as in `photos()`.
    func photoRecords(ids: [UUID]) throws -> [PhotoRecord] {
        guard !ids.isEmpty else { return [] }
        let list = String(decoding: try JSONEncoder().encode(ids.map(\.uuidString)), as: UTF8.self)
        return decodeReadable(try rows("SELECT payload FROM photos WHERE id IN (SELECT value FROM json_each(?))", [.text(list)]), as: PhotoRecord.self, kind: "photos")
    }
}
