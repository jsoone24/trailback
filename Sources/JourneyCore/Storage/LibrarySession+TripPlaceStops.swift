import Foundation

/// The 위치 of a trip (`TripPlaceStop`), kept as added revisions under their own kind, and the landmark
/// answers the itinerary's 제안 행 take back.
extension LibrarySession {
    static let placeStopKind = "tripPlaceStop"

    /// Every revision of a trip's stops, in the order they were kept.
    public func tripPlaceStopRevisions(tripID: UUID) throws -> [TripPlaceStop] {
        try database.entities(Self.placeStopKind, as: TripPlaceStop.self).filter { $0.tripID == tripID }
    }

    /// The trip's stops now, in time order.
    public func tripPlaceStops(tripID: UUID) throws -> [TripPlaceStop] {
        TripPlaceStop.current(try tripPlaceStopRevisions(tripID: tripID))
    }

    /// Keeps revisions of a trip's stops (a new stop, a change, a removal, a suggestion turned down) in
    /// one write. The library is copied first when it has never held a stop: this kind is new to it.
    /// The trip's route reads the stops from its next calculation on (`tripWorkspace`).
    @discardableResult public func savePlaceStops(_ revisions: [TripPlaceStop]) throws -> [TripPlaceStop] {
        guard let tripID = revisions.first?.tripID else { return [] }
        guard revisions.allSatisfy({ $0.tripID == tripID }), try currentTrip(id: tripID) != nil else {
            throw LibraryError.temporal(String(localized: "이 여행의 위치만 저장할 수 있습니다."))
        }
        for revision in revisions {
            guard revision.coordinate != nil, revision.time.timeIntervalSince1970.isFinite, revision.name.count <= 200 else {
                throw LibraryError.temporal(String(localized: "위치의 이름(200자 이내)·좌표·시각을 확인하세요."))
            }
        }
        if try database.scalar("SELECT EXISTS(SELECT 1 FROM entities WHERE kind=?)", [.text(Self.placeStopKind)]) != "1" {
            snapshotBeforeAutomaticRewrite("first place stop")
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            for revision in revisions { try database.insert(revision, id: revision.revisionID, kind: Self.placeStopKind) }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return try tripPlaceStops(tripID: tripID)
    }

    /// Answers taken back with nothing before them (`LandmarkVisitAnswer.Decision.cleared`): a kind of
    /// their own, which a build that does not know them never reads.
    static let clearedAnswerKind = "landmarkVisitAnswerCleared"

    /// Takes back the owner's answer `undoing` to a landmark visit (⌘Z of 명소 추가, 추천 지우기, 대신 or
    /// 일정에서 빼기): the answer about the same photos in force before it is given again, newest of all, so
    /// an added landmark stays added; with none before it, an answer that says nothing, so `visit` (the
    /// visit as it was before the answer) shows again as a guess. Nothing is deleted.
    @discardableResult public func clearLandmarkAnswer(tripID: UUID, restoring visit: RecallLandmarkVisit,
                                                       undoing decision: LandmarkVisitAnswer.Decision? = nil) throws -> RecallLandmarkVisitSet? {
        guard let set = try recallLandmarkVisits(tripID: tripID) else { return nil }
        let answers = try landmarkVisitAnswers(tripID: tripID)
        var about = LandmarkVisitAnswer.latestFirst(answers).filter { LandmarkVisitAnswer.jaccard($0.memberPhotoIDs, visit.memberPhotoIDs) >= 0.5 }
        // The newest is the answer taken back; the one after it was in force before.
        if !about.isEmpty, decision == nil || about[0].decision == decision { about.removeFirst() }
        let answer = about.first?.renewed() ?? LandmarkVisitAnswer(tripID: tripID, visit: visit, decision: .cleared)
        let kind = answer.decision == .cleared ? Self.clearedAnswerKind : "landmarkVisitAnswer"
        var times = Dictionary(set.visits.flatMap { visit in visit.memberPhotoIDs.map { ($0, visit.start) } }, uniquingKeysWith: { a, _ in a })
        for id in visit.memberPhotoIDs where times[id] == nil { times[id] = visit.start }
        let updated = RecallLandmarkVisitSet(tripID: tripID, analysisID: set.analysisID, storeBuildID: set.storeBuildID,
            visits: LandmarkVisitAnswer.apply(answers + [answer], to: set.visits, photoTimes: times, restoring: visit))
        if kind == Self.clearedAnswerKind,
           try database.scalar("SELECT EXISTS(SELECT 1 FROM entities WHERE kind=?)", [.text(kind)]) != "1" {
            snapshotBeforeAutomaticRewrite("first landmark answer taken back")
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.insert(answer, id: answer.id, kind: kind)
            try replace(kind: "recallLandmarkVisits", tripID: tripID, with: updated, id: updated.id)
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return updated
    }
}
