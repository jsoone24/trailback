import Foundation

/// A landmark the trip's photos were taken at, worked out at 다시 계산 from the offline place store's
/// footprints (`LandmarkVisitRecognizer`) and kept in the library, so viewing never needs the store.
/// It is a guess until the owner answers it: it names a group of photos, never moves one, and never
/// hides how the trip got there.
public struct RecallLandmarkVisit: Codable, Identifiable, Equatable, Sendable {
    /// Stable for the same landmark and first photo, so an itinerary row keeps its identity.
    public let id: UUID
    public let landmarkKey: Int64
    public let names: OfflineNames
    public let placeClass: OfflinePlaceClass
    /// A point inside the landmark: where its map pin stands.
    public let latitude: Double, longitude: Double
    /// In time order.
    public let memberPhotoIDs: [UUID]
    public let start: Date, end: Date
    public let score: Int
    public let evidence: LandmarkVisitRecognizer.Evidence
    /// Other landmarks the same photos could be at, best first; the owner can pick one.
    public let alternatives: [LandmarkVisitRecognizer.Alternative]
    /// The owner said this is the place (or chose it).
    public let isConfirmed: Bool

    /// Korean first: the name the app keeps and compares (an answer records it).
    public var title: String { names.preferred() ?? String(localized: "이름 없는 명소") }
    /// The landmark's name in the app's language, else its own (local) name (`OfflineNames.shown`).
    public var shownTitle: String { names.shown ?? title }
    public var coordinate: GeoCoordinate? { try? GeoCoordinate(latitude: latitude, longitude: longitude) }
    /// The same visit under the store's new names for its landmark and alternatives.
    func renamed(_ names: OfflineNames, alternatives: [LandmarkVisitRecognizer.Alternative]) -> Self {
        RecallLandmarkVisit(landmarkKey: landmarkKey, names: names, placeClass: placeClass, latitude: latitude, longitude: longitude,
            memberPhotoIDs: memberPhotoIDs, start: start, end: end, score: score, evidence: evidence, alternatives: alternatives,
            isConfirmed: isConfirmed)
    }
    /// The local vision model read its photos as somewhere else, and the owner has not said 맞아요: the
    /// guess is kept and still names its photos, but reads more quietly and gives way to another guess
    /// about as good, until a new reading or the owner says otherwise.
    public var isDemoted: Bool { !isConfirmed && evidence.vision == false }
    /// The model read its photos as this landmark (still a guess until the owner says 맞아요).
    public var isSeenInPhotos: Bool { evidence.vision == true }

    init(landmarkKey: Int64, names: OfflineNames, placeClass: OfflinePlaceClass, latitude: Double, longitude: Double,
         memberPhotoIDs: [UUID], start: Date, end: Date, score: Int, evidence: LandmarkVisitRecognizer.Evidence,
         alternatives: [LandmarkVisitRecognizer.Alternative], isConfirmed: Bool) {
        id = (try? PhotoEvidenceIdentifier.make("landmark-visit-v1:\(landmarkKey):\(memberPhotoIDs.first?.uuidString ?? "")")) ?? UUID()
        self.landmarkKey = landmarkKey; self.names = names; self.placeClass = placeClass
        self.latitude = latitude; self.longitude = longitude; self.memberPhotoIDs = memberPhotoIDs
        self.start = start; self.end = end; self.score = score; self.evidence = evidence
        self.alternatives = alternatives; self.isConfirmed = isConfirmed
    }

    /// What follows a landmark's name in the journal and the book until the owner says 맞아요: the guess
    /// reads as one, the way other inferred text there does.
    public static func inferredSuffix(_ context: RecallPhotoEpisodeContext?, in landmarks: RecallLandmarkVisitSet?) -> String {
        guard let context, context.basis == .landmarkVisit else { return "" }
        return landmarks?.visit(context.id)?.isConfirmed == true ? "" : " · 추정"
    }

    /// The itinerary and map's photo association for this visit: its photos only, never the ones taken
    /// on the way there or between two visits.
    public var context: RecallPhotoEpisodeContext {
        RecallPhotoEpisodeContext(id: id, sourceID: id, reviewID: nil, basis: .landmarkVisit, title: title, start: start, end: end,
            coordinate: coordinate, radiusMeters: 300, mode: .unknown, sourcePath: "offline-places:\(landmarkKey)",
            memberPhotoIDs: Set(memberPhotoIDs), languageTitle: names.isEmpty ? nil : names.shown)
    }
}

/// A trip's landmark visits from its last calculation.
public struct RecallLandmarkVisitSet: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let analysisID: UUID?
    /// The store whose footprints the visits were found in.
    public let storeBuildID: String
    public let recognizerVersion: Int
    public let visits: [RecallLandmarkVisit]

    init(tripID: UUID, analysisID: UUID?, storeBuildID: String, visits: [RecallLandmarkVisit]) {
        id = UUID(); self.tripID = tripID; self.analysisID = analysisID; self.storeBuildID = storeBuildID
        recognizerVersion = LandmarkVisitRecognizer.version; self.visits = visits
    }
    /// The same set, its visits renamed after the store was built again.
    init(id: UUID, tripID: UUID, analysisID: UUID?, storeBuildID: String, recognizerVersion: Int, visits: [RecallLandmarkVisit]) {
        self.id = id; self.tripID = tripID; self.analysisID = analysisID; self.storeBuildID = storeBuildID
        self.recognizerVersion = recognizerVersion; self.visits = visits
    }

    /// The photo associations of these visits, for `RecallPhotoEpisodeContext.sources`; a demoted guess
    /// is among them, so the owner can still answer it.
    public var contexts: [RecallPhotoEpisodeContext] { visits.map(\.context) }
    /// The spans of the visits, for a caller that treats the time at one landmark as one stay.
    public var intervals: [DateInterval] { visits.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) } }
    public func visit(_ id: UUID) -> RecallLandmarkVisit? { visits.first { $0.id == id } }
    /// The visit `seen` stands for now: itself, or after a recalculation gave it another first photo (and so
    /// another id), the visit of the same landmark that shares the most of its photos. Nil when none shares one.
    public func visit(matching seen: RecallLandmarkVisit) -> RecallLandmarkVisit? {
        if let same = visit(seen.id) { return same }
        let photos = Set(seen.memberPhotoIDs)
        return visits.filter { $0.landmarkKey == seen.landmarkKey && $0.memberPhotoIDs.contains(where: photos.contains) }
            .max { LandmarkVisitAnswer.jaccard($0.memberPhotoIDs, seen.memberPhotoIDs) < LandmarkVisitAnswer.jaccard($1.memberPhotoIDs, seen.memberPhotoIDs) }
    }
}

/// The landmarks near a trip that any position came close to, kept with the visits so that they can be
/// worked out again, and an answer applied, without the store.
struct RecallLandmarkCandidateSet: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let tripID: UUID
    let storeBuildID: String
    let candidates: [RecallLandmarkCandidate]
    static let maximumPerDay = 60
}

/// The owner's answer to a landmark visit. Kept, never edited: the latest answer about the same photos wins.
public struct LandmarkVisitAnswer: Codable, Identifiable, Equatable, Sendable {
    public enum Decision: Codable, Equatable, Sendable {
        /// 맞아요.
        case confirmed
        /// 여기가 아니에요.
        case rejected
        /// 대신 <name>.
        case chose(key: Int64, name: String, latitude: Double, longitude: Double)
        /// No answer: the first answer about these photos taken back (⌘Z). Being the newest about its
        /// photos, it outweighs every answer before it, so the visit is a guess again, and a landmark
        /// turned down there is not. Kept under a kind of its own (`clearedAnswerKind`), so a build that
        /// does not know it reads the other answers as before.
        case cleared
    }
    public private(set) var id: UUID
    public let tripID: UUID
    public let memberPhotoIDs: [UUID]
    /// The landmark the visit named when the owner answered.
    public let landmarkKey: Int64
    public let landmarkName: String
    public let latitude: Double, longitude: Double
    public let decision: Decision
    public private(set) var decidedAt: Date
    /// The names and kind of the landmark the answer settles on (the visit's for 맞아요, the chosen one's
    /// for 대신), so the visit keeps them when a recalculation no longer offers that landmark first.
    /// Nil in answers kept before they were recorded.
    public let names: OfflineNames?
    public let placeClass: OfflinePlaceClass?

    public init(tripID: UUID, visit: RecallLandmarkVisit, decision: Decision, decidedAt: Date = Date(),
                chosen: (names: OfflineNames, placeClass: OfflinePlaceClass)? = nil) {
        id = UUID(); self.tripID = tripID; memberPhotoIDs = visit.memberPhotoIDs; landmarkKey = visit.landmarkKey
        landmarkName = visit.title; latitude = visit.latitude; longitude = visit.longitude
        self.decision = decision; self.decidedAt = decidedAt
        if case .chose = decision {
            names = chosen?.names; placeClass = chosen?.placeClass
        } else {
            names = visit.names; placeClass = visit.placeClass
        }
    }

    /// The same answer given again now: newest of all about its photos (⌘Z bringing back the answer
    /// that was in force before the one taken back).
    public func renewed(decidedAt: Date = Date()) -> Self {
        var copy = self
        copy.id = UUID(); copy.decidedAt = decidedAt
        return copy
    }

    static func jaccard(_ a: [UUID], _ b: [UUID]) -> Double {
        let x = Set(a), y = Set(b)
        let union = x.union(y).count
        return union == 0 ? 0 : Double(x.intersection(y).count) / Double(union)
    }

    /// Whether a visit is about the photos an answer was given for: half of both in common, or more than
    /// half of the answered photos (photos that join at a recalculation do not undo an answer).
    static func covers(_ answered: [UUID], _ visit: [UUID]) -> Bool {
        guard !answered.isEmpty else { return false }
        let common = Set(answered).intersection(visit).count
        return jaccard(answered, visit) >= 0.5 || Double(common) > 0.5 * Double(Set(answered).count)
    }

    /// The answers still in force: of answers about the same photos (half of them or more in common),
    /// only the latest.
    static func effective(_ answers: [Self]) -> [Self] {
        var kept: [Self] = []
        for answer in latestFirst(answers) where !kept.contains(where: { jaccard($0.memberPhotoIDs, answer.memberPhotoIDs) >= 0.5 }) {
            kept.append(answer)
        }
        return kept.sorted { $0.decidedAt < $1.decidedAt }
    }

    static func latestFirst(_ answers: [Self]) -> [Self] {
        answers.sorted { $0.decidedAt != $1.decidedAt ? $0.decidedAt > $1.decidedAt : $0.id.uuidString > $1.id.uuidString }
    }

    /// The landmarks the owner turned down for some photos, from every answer: 여기가 아니에요 turns down the
    /// landmark it was about, and 대신 the one it replaced. A later 맞아요 or 대신 naming the same landmark
    /// for the same photos takes it back.
    static func rejections(_ answers: [Self]) -> [(key: Int64, photos: [UUID])] {
        var rejected: [(key: Int64, photos: [UUID])] = []
        for answer in latestFirst(answers).reversed() {
            let named: Int64? = switch answer.decision {
            case .confirmed, .cleared: answer.landmarkKey
            case .chose(let key, _, _, _): key
            case .rejected: nil
            }
            if let named {
                rejected.removeAll { $0.key == named && jaccard($0.photos, answer.memberPhotoIDs) >= 0.5 }
            }
            switch answer.decision {
            case .rejected: rejected.append((answer.landmarkKey, answer.memberPhotoIDs))
            case .chose(let key, _, _, _) where key != answer.landmarkKey: rejected.append((answer.landmarkKey, answer.memberPhotoIDs))
            default: break
            }
        }
        return rejected
    }

    /// Visits with the owner's answers applied. An answer covers a visit about the same photos (`covers`):
    /// 맞아요 keeps it (even when the thresholds would now drop it), 여기가 아니에요 removes that landmark
    /// for those photos for good, and 대신 names the chosen landmark instead, as confirmed. An answer taken
    /// back makes a confirmed visit of its photos a guess again, the landmark it was before the answer;
    /// `restoring` is that guess, put back even where no visit is left (one turned down, then ⌘Z).
    static func apply(_ answers: [Self], to visits: [RecallLandmarkVisit], photoTimes: [UUID: Date],
                      restoring: RecallLandmarkVisit? = nil) -> [RecallLandmarkVisit] {
        var result = visits
        // The visits the owner's 맞아요 and 대신 make here; every other visit of a landmark turned down for
        // its photos goes at the end.
        var settled = Set<UUID>()
        for answer in effective(answers) {
            var match: Int?, best = 0.5
            for index in result.indices {
                let overlap = jaccard(result[index].memberPhotoIDs, answer.memberPhotoIDs)
                if overlap > best || (overlap == best && match == nil) { match = index; best = overlap }
            }
            switch answer.decision {
            case .rejected:
                continue
            case .cleared:
                let restore = restoring.flatMap { jaccard($0.memberPhotoIDs, answer.memberPhotoIDs) >= 0.5 ? $0 : nil }
                if let match, result[match].isConfirmed || restore != nil {
                    let base = restore ?? result[match]
                    result[match] = RecallLandmarkVisit(landmarkKey: answer.landmarkKey, names: answer.names ?? base.names,
                        placeClass: answer.placeClass ?? base.placeClass, latitude: answer.latitude, longitude: answer.longitude,
                        memberPhotoIDs: result[match].memberPhotoIDs, start: result[match].start, end: result[match].end,
                        score: base.score, evidence: base.evidence, alternatives: base.alternatives, isConfirmed: false)
                } else if match == nil, let restore {
                    result.append(restore)
                }
            case .confirmed, .chose:
                var key = answer.landmarkKey, name = answer.landmarkName, latitude = answer.latitude, longitude = answer.longitude
                if case .chose(let chosen, let chosenName, let lat, let lon) = answer.decision {
                    key = chosen; name = chosenName; latitude = lat; longitude = lon
                }
                let base: RecallLandmarkVisit? = match.map { result[$0] }
                let members: [UUID] = base?.memberPhotoIDs ?? answer.memberPhotoIDs.filter { photoTimes[$0] != nil }
                guard !members.isEmpty else { continue }
                let times: [Date] = members.compactMap { photoTimes[$0] }
                let start: Date = base?.start ?? times.min() ?? answer.decidedAt
                let end: Date = base?.end ?? times.max() ?? answer.decidedAt
                var names = answer.names ?? OfflineNames(name: name)
                var placeClass = answer.placeClass ?? OfflinePlaceClass.attraction
                if let base, base.landmarkKey == key {
                    names = base.names; placeClass = base.placeClass; latitude = base.latitude; longitude = base.longitude
                }
                let evidence = base?.evidence ?? LandmarkVisitRecognizer.Evidence(dwellSeconds: end.timeIntervalSince(start), photos: members.count,
                                                                                 insideFraction: 0, headingHits: 0, vision: nil)
                let alternatives = (base?.alternatives ?? []).filter { $0.key != key }
                let visit = RecallLandmarkVisit(landmarkKey: key, names: names, placeClass: placeClass, latitude: latitude,
                    longitude: longitude, memberPhotoIDs: members, start: start, end: end, score: base?.score ?? 100,
                    evidence: evidence, alternatives: alternatives, isConfirmed: true)
                if let match { result[match] = visit } else { result.append(visit) }
                settled.insert(visit.id)
                // The owner's place takes its photos from any other visit.
                let taken = Set(members)
                result = result.compactMap { other in
                    guard other.id != visit.id, other.memberPhotoIDs.contains(where: taken.contains) else { return other }
                    let left = other.memberPhotoIDs.filter { !taken.contains($0) }
                    guard !left.isEmpty else { return nil }
                    return RecallLandmarkVisit(landmarkKey: other.landmarkKey, names: other.names, placeClass: other.placeClass,
                        latitude: other.latitude, longitude: other.longitude, memberPhotoIDs: left, start: other.start, end: other.end,
                        score: other.score, evidence: other.evidence, alternatives: other.alternatives, isConfirmed: other.isConfirmed)
                }
            }
        }
        let rejected = rejections(answers)
        result = result.filter { visit in
            settled.contains(visit.id) || !rejected.contains { $0.key == visit.landmarkKey && covers($0.photos, visit.memberPhotoIDs) }
        }
        return result.sorted { $0.start != $1.start ? $0.start < $1.start : $0.landmarkKey < $1.landmarkKey }
    }
}

extension LibrarySession {
    /// The landmark visits the last calculation kept for a trip, with the owner's answers applied.
    public func recallLandmarkVisits(tripID: UUID) throws -> RecallLandmarkVisitSet? {
        try database.entities("recallLandmarkVisits", as: RecallLandmarkVisitSet.self).last { $0.tripID == tripID }
    }

    /// The spans of a trip's landmark visits (time spent at one landmark).
    public func landmarkVisitIntervals(tripID: UUID) throws -> [DateInterval] { try recallLandmarkVisits(tripID: tripID)?.intervals ?? [] }

    func landmarkVisitAnswers(tripID: UUID) throws -> [LandmarkVisitAnswer] {
        (try database.entities("landmarkVisitAnswer", as: LandmarkVisitAnswer.self)
            + database.entities(Self.clearedAnswerKind, as: LandmarkVisitAnswer.self)).filter { $0.tripID == tripID }
    }

    func landmarkCandidates(tripID: UUID) throws -> RecallLandmarkCandidateSet? {
        try database.entities("recallLandmarkCandidates", as: RecallLandmarkCandidateSet.self).last { $0.tripID == tripID }
    }

    /// Keeps the owner's answer to a visit and applies it to the trip's kept visits at once.
    @discardableResult public func answerLandmarkVisit(tripID: UUID, visitID: UUID, decision: LandmarkVisitAnswer.Decision) throws -> RecallLandmarkVisitSet? {
        guard let set = try recallLandmarkVisits(tripID: tripID), let visit = set.visit(visitID) else { return nil }
        return try answer(visit, in: set, tripID: tripID, decision: decision)
    }

    /// The same for the visit as the owner saw it: when the trip's visits were worked out again since, the
    /// answer goes to the visit that stands for it now (`RecallLandmarkVisitSet.visit(matching:)`), which is
    /// returned with the updated set. Nil when no visit does, and nothing is kept.
    public func answerLandmarkVisit(tripID: UUID, seen: RecallLandmarkVisit, decision: LandmarkVisitAnswer.Decision) throws
        -> (set: RecallLandmarkVisitSet, visit: RecallLandmarkVisit)? {
        guard let set = try recallLandmarkVisits(tripID: tripID), let visit = set.visit(matching: seen) else { return nil }
        return (try answer(visit, in: set, tripID: tripID, decision: decision), visit)
    }

    private func answer(_ visit: RecallLandmarkVisit, in set: RecallLandmarkVisitSet, tripID: UUID,
                        decision: LandmarkVisitAnswer.Decision) throws -> RecallLandmarkVisitSet {
        var chosen: (names: OfflineNames, placeClass: OfflinePlaceClass)?
        if case .chose(let key, let name, _, _) = decision {
            chosen = try landmarkCandidates(tripID: tripID)?.candidates.first { $0.key == key }.map { ($0.names, $0.placeClass) }
                ?? (OfflineNames(name: name), .attraction)
        }
        let answer = LandmarkVisitAnswer(tripID: tripID, visit: visit, decision: decision, chosen: chosen)
        let times = Dictionary(set.visits.flatMap { visit in visit.memberPhotoIDs.map { ($0, visit.start) } }, uniquingKeysWith: { a, _ in a })
        // Every earlier answer too, so that a landmark turned down before stays down.
        let updated = RecallLandmarkVisitSet(tripID: tripID, analysisID: set.analysisID, storeBuildID: set.storeBuildID,
            visits: LandmarkVisitAnswer.apply(try landmarkVisitAnswers(tripID: tripID) + [answer], to: set.visits, photoTimes: times))
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.insert(answer, id: answer.id, kind: "landmarkVisitAnswer")
            try replace(kind: "recallLandmarkVisits", tripID: tripID, with: updated, id: updated.id)
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return updated
    }

    /// For a trip that has no visits kept at all (its 경로 다시 찾기 never ran, or never had the place
    /// store): the visits are worked out once, as that calculation does, so they do not wait for one.
    /// `places` is asked only then. Visits kept by an older recognizer (`LandmarkVisitRecognizer.version`)
    /// are worked out again from the landmarks kept with them, without the store (with it when no landmarks
    /// are kept), the owner's answers applied as at any recalculation. nil when current visits are already
    /// kept (nothing is done and the store is not opened), when there is no store to ask, or when nothing
    /// new is kept after it.
    @discardableResult public func recognizeMissingLandmarkVisits(tripID: UUID, days: [DateInterval] = [],
        places: @Sendable () async -> OfflinePlaceStore?) async throws -> RecallLandmarkVisitSet? {
        let kept = try recallLandmarkVisits(tripID: tripID)
        if let kept {
            guard kept.recognizerVersion < LandmarkVisitRecognizer.version else { return nil }
            if try landmarkCandidates(tripID: tripID) != nil {
                let again = try recognizeLandmarkVisits(tripID: tripID, places: nil, days: days)
                return again?.id == kept.id ? nil : again
            }
        }
        guard let store = await places() else { return nil }
        try Task.checkCancellation()
        let again = try recognizeLandmarkVisits(tripID: tripID, places: store, days: days)
        return kept != nil && again?.id == kept?.id ? nil : again
    }

    /// Works out which landmarks the trip's photos were taken at and keeps them in the library.
    ///
    /// With `places` the landmarks near the trip's positions are read from the store and kept with the
    /// visits; without it (or when it stops answering) the landmarks kept last time are used, and with
    /// none kept the previous visits stay as they are. Nothing throws for a missing store. `days` are the
    /// trip's days (a visit never spans two); empty, the trip's calendar days in its own zone.
    @discardableResult public func recognizeLandmarkVisits(tripID: UUID, places: OfflinePlaceStore?, days: [DateInterval] = [],
                                                          progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> RecallLandmarkVisitSet? {
        let previous = try recallLandmarkVisits(tripID: tripID)
        let kept = try landmarkCandidates(tripID: tripID)
        guard places != nil || kept != nil else { return previous }
        let workspace = try tripWorkspace(tripID: tripID)
        guard !workspace.isHistorical else { return previous }
        var input = try landmarkEvidence(workspace, days: days)
        let positions = input.samples.map(\.point)
        var storeBuildID = kept?.storeBuildID ?? previous?.storeBuildID ?? ""
        var candidates = kept?.candidates, fromStore = false
        // A store built for another area knows nothing of this trip: it is as if it was not asked.
        if let places, positions.contains(where: places.covers) {
            let boxes = Self.landmarkBoxes(around: positions)
            var found: [Int64: LandmarkFootprint] = [:], done = 0
            progress?(0, boxes.count)
            // Fifty boxes a chunk, each chunk on its own connection; the chunks are taken in order up to
            // the first the store did not answer, as when they were asked in turn.
            let chunks = stride(from: 0, to: boxes.count, by: 50).map { Array(boxes[$0..<min(boxes.count, $0 + 50)]) }
            let asked = try OfflinePlaceStoreInUse.askInOrder(chunks, of: places) { reader, chunk in
                try chunk.flatMap { try reader.landmarks(in: $0, minRank: Self.visitRank, squares: true) }
            }
            for (chunk, landmarks) in zip(chunks, asked.answers) {
                for landmark in landmarks where RecallLandmarkCandidate.isVisitable(landmark) { found[landmark.key] = landmark }
                done += chunk.count
                progress?(done, boxes.count)
            }
            if asked.complete {
                candidates = found.values.sorted { $0.key < $1.key }.map(RecallLandmarkCandidate.init)
                storeBuildID = places.namesID
                fromStore = true
            }
        }
        try Task.checkCancellation()
        guard var candidates else { return previous }
        input.candidates = candidates
        // Only what some position came close to is worth keeping: on each day the best known, so a long
        // trip keeps each day's small places (a museum in a park) as a short one does.
        let touched = LandmarkVisitRecognizer.touched(input, width: routingWorkers)
        let ranked = candidates.filter { touched[$0.key] != nil }
            .sorted { $0.rank != $1.rank ? $0.rank > $1.rank : $0.key < $1.key }
        var perDay: [Int: Int] = [:]
        candidates = ranked.filter { candidate in
            var keep = false
            for day in touched[candidate.key] ?? [] where perDay[day, default: 0] < RecallLandmarkCandidateSet.maximumPerDay {
                perDay[day, default: 0] += 1; keep = true
            }
            return keep
        }.sorted { $0.key < $1.key }
        input.candidates = candidates
        let byKey = Dictionary(candidates.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        // What the local model read in the photos before (`checkLandmarkVisits`): kept readings only, nothing is asked here.
        let found = LandmarkVisitRecognizer.recognize(input, width: routingWorkers, vision: try landmarkVision(tripID: tripID)).compactMap { visit -> RecallLandmarkVisit? in
            guard let landmark = byKey[visit.key] else { return nil }
            return RecallLandmarkVisit(landmarkKey: visit.key, names: landmark.names, placeClass: landmark.placeClass,
                latitude: landmark.latitude, longitude: landmark.longitude, memberPhotoIDs: visit.memberPhotoIDs,
                start: visit.start, end: visit.end, score: Int(visit.score.rounded()), evidence: visit.evidence,
                alternatives: visit.alternatives, isConfirmed: false)
        }
        let times = Dictionary(workspace.photos.compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let visits = LandmarkVisitAnswer.apply(try landmarkVisitAnswers(tripID: tripID), to: found, photoTimes: times)
        let candidateSet = RecallLandmarkCandidateSet(id: UUID(), tripID: tripID, storeBuildID: storeBuildID, candidates: candidates)
        let set = RecallLandmarkVisitSet(tripID: tripID, analysisID: workspace.analysis?.id, storeBuildID: storeBuildID, visits: visits)
        // Only landmarks just read from the store replace the kept ones: those narrowed from the kept ones by
        // today's positions stay kept whole, so a landmark a later change of the photos comes near is still known.
        let writesCandidates = fromStore && (kept?.candidates != candidates || kept?.storeBuildID != storeBuildID)
        if let previous, previous.visits == visits, previous.storeBuildID == storeBuildID, !writesCandidates,
           previous.recognizerVersion == LandmarkVisitRecognizer.version { return previous }
        try database.execute("BEGIN IMMEDIATE")
        do {
            if writesCandidates {
                try replace(kind: "recallLandmarkCandidates", tripID: tripID, with: candidateSet, id: candidateSet.id)
            }
            try replace(kind: "recallLandmarkVisits", tripID: tripID, with: set, id: set.id)
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return set
    }

    func replace<T: Encodable>(kind: String, tripID: UUID, with record: T, id: UUID) throws {
        for old in try database.entities(kind, as: LandmarkTripRow.self) where old.tripID == tripID {
            try database.execute("DELETE FROM entities WHERE id=? AND kind=?", [.text(old.id.uuidString), .text(kind)])
        }
        try database.insert(record, id: id, kind: kind)
    }

    /// The trip's positions as visit evidence: photos with their own GPS (and its error), location
    /// records within 200 m, estimated photo positions that may join a visit, and the stretches it moved fast.
    /// A photo's own reading that the map sets aside (`PhotoFixFusion.setAside`: an old position the camera
    /// kept repeating, a jump, a rough guess) is no evidence of where it was taken: it may join a visit by its
    /// time at the place the other readings put it, as an estimate does, never make one. Without this, a
    /// camera still repeating the last place it had a position (underground, between two buildings) would
    /// keep the photos taken in the next building at the first one. A reading the owner chose to keep stays evidence.
    func landmarkEvidence(_ workspace: TripWorkspace, days: [DateInterval]) throws -> LandmarkVisitRecognizer.Input {
        var errors: [UUID: Double] = [:]
        for point in workspace.observations where point.origin == .photoGPS {
            let parts = point.sourcePath.split(separator: "/")
            if parts.count >= 2, let id = UUID(uuidString: String(parts[1])), let error = point.accuracyMeters { errors[id] = error }
        }
        let records = Dictionary(try database.photoRecords(ids: workspace.photos.map(\.id)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = try trustedRecordedPhotoIDs(tripID: workspace.revision.trip.id)
        let asides = PhotoFixFusion.asides(PhotoFixFusion.embeddedFixes(workspace.photos) { records[$0]?.metadata })
        let aside = asides.all.subtracting(asides.roughOnly).subtracting(kept)
        let estimates = aside.isEmpty ? [:] : PhotoFixFusion.placements(workspace.photos, trusted: kept) { records[$0]?.metadata }
        var samples: [LandmarkVisitRecognizer.Sample] = [], estimated: [LandmarkVisitRecognizer.EstimatedPhoto] = []
        for photo in workspace.photos where photo.manualAnchor == nil || photo.manualAnchor?.isEstimate == true || photo.locationBasis == .humanAnchor {
            guard let time = photo.time, let coordinate = photo.coordinate, !coordinate.isNullIsland else { continue }
            let point = E7Point(latitude: coordinate.latitude, longitude: coordinate.longitude)
            switch photo.locationBasis {
            case .embedded where aside.contains(photo.id):
                if let estimate = estimates[photo.id], !estimate.isNullIsland {
                    estimated.append(.init(id: photo.id, time: time, point: E7Point(latitude: estimate.latitude, longitude: estimate.longitude), setAside: true))
                }
            case .embedded: samples.append(.init(time: time, point: point, error: errors[photo.id], kind: .photo(photo.id)))
            // An estimate, also one the owner accepted after a time change: it may join a visit, never make one.
            case .reviewedEstimate: estimated.append(.init(id: photo.id, time: time, point: point))
            // Placed by the owner: the surest position there is.
            case .humanAnchor: samples.append(.init(time: time, point: point, error: 15, kind: .photo(photo.id)))
            case .unknown: break
            }
        }
        let byID = Dictionary(workspace.observations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for point in workspace.observations where point.origin.isTrackEvidence && (point.accuracyMeters ?? 0) <= 200 {
            samples.append(.init(time: point.timestamp, point: E7Point(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude),
                                 error: point.accuracyMeters, kind: .fix))
        }
        // Rides, drives and flights: train rides, and moves whose ends are more than 5 m/s apart.
        var fast = try recallRailLines(tripID: workspace.revision.trip.id).map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
        for movement in workspace.analysis?.movements ?? [] {
            let seconds = movement.end.timeIntervalSince(movement.start)
            guard seconds > 120, let first = movement.pointIDs.first.flatMap({ byID[$0] }), let last = movement.pointIDs.last.flatMap({ byID[$0] }) else { continue }
            if GeoMath.distance(first.coordinate, last.coordinate) / seconds > 5 { fast.append(DateInterval(start: movement.start, end: movement.end)) }
        }
        let spans = days.isEmpty ? ((try? TripRecallDay.days(for: workspace.revision.trip)) ?? []).map(\.interval) : days
        // Stays that run past the end of a day: where the trip slept.
        let nights = (workspace.analysis?.visits ?? []).filter { stay in
            spans.contains { $0.end > stay.start && $0.end < stay.end }
        }.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
        return .init(candidates: [], samples: samples, estimated: estimated, fast: fast, days: spans, nights: nights)
    }

    /// The least rank of a landmark a visit is looked for at, and the rows that question reads (squares too).
    static let visitRank = 15
    static let visitKinds = OfflinePlaceKinds.landmarks(minRank: visitRank, squares: true)

    /// The boxes asked of the store: every ~1 km cell a position falls in, 300 m around it.
    static func landmarkBoxes(around points: [E7Point]) -> [E7Box] {
        let cell = 100_000 // 0.01°
        var cells = Set<[Int]>()
        for point in points { cells.insert([Int(floor(Double(point.lat) / Double(cell))), Int(floor(Double(point.lon) / Double(cell)))]) }
        return cells.sorted { $0[0] != $1[0] ? $0[0] < $1[0] : $0[1] < $1[1] }.map { key in
            let south = Int64(key[0] * cell), west = Int64(key[1] * cell)
            let latitude = (Double(south) + Double(cell) / 2) / 1e7
            let dLat = Int64(300 / 111_195.0 * 1e7), dLon = Int64(300 / max(1_000, 111_195 * cos(latitude * .pi / 180)) * 1e7)
            return E7Box(south: max(-900_000_000, south - dLat), west: max(-1_800_000_000, west - dLon),
                         north: min(900_000_000, south + Int64(cell) + dLat), east: min(1_800_000_000, west + Int64(cell) + dLon))
        }
    }
}

/// The two fields every per-trip landmark record has, for replacing a trip's record.
private struct LandmarkTripRow: Decodable { let id: UUID; let tripID: UUID }
