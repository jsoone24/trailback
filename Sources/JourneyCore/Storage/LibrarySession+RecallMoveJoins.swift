import Foundation

/// The owner's joins and cuts of a trip's moves (`RecallMoveJoin`): appended, never changed in place.
extension LibrarySession {
    public func recallMoveJoinHistory(tripID: UUID) throws -> [RecallMoveJoin] {
        try database.entities(RecallMoveJoin.entityKind, as: RecallMoveJoin.self).filter { $0.tripID == tripID }
    }

    /// The joins and cuts in force on a trip now, oldest first, each over the span its photos give now. A
    /// past version of the trip is only read and has none.
    public func activeRecallMoveJoins(tripID: UUID) throws -> [RecallMoveJoin.Active] {
        let workspace = try tripWorkspace(tripID: tripID)
        guard !workspace.isHistorical else { return [] }
        return RecallMoveJoin.active(try recallMoveJoinHistory(tripID: tripID), photoTimes: Self.moveJoinPhotoTimes(workspace))
    }

    /// Saves a join or a cut from `start` to `end` as a new chain, anchored on the trip's photos at those
    /// times (`RecallMoveJoin.anchored`), with how far `start` and `end` lie from them, so the span stays the
    /// one asked for. `takesPhotos`: a join that takes in the photos beside its moves too.
    @discardableResult public func saveRecallMoveJoin(tripID: UUID, kind: RecallMoveJoin.Kind, start: Date, end: Date,
                                                      takesPhotos: Bool = false) throws -> RecallMoveJoin {
        let workspace = try tripWorkspace(tripID: tripID)
        guard !workspace.isHistorical else { throw LibraryError.temporal(String(localized: "지난 여행 기록의 이동은 합치거나 나눌 수 없습니다.")) }
        let timed = Self.moveJoinPhotoTimes(workspace).map { (id: $0.key, time: $0.value) }.sorted { ($0.time, $0.id.uuidString) < ($1.time, $1.id.uuidString) }
        guard let value = RecallMoveJoin.anchored(tripID: tripID, kind: kind, timed: timed, start: start, end: end, takesPhotos: takesPhotos) else {
            throw LibraryError.temporal(String(localized: "이 구간에 기준이 될 사진이 없어 이동을 합치거나 나눌 수 없습니다."))
        }
        try value.validate()
        try database.insert(value, id: value.id, kind: RecallMoveJoin.entityKind)
        return value
    }

    /// Takes a join or cut back: the moves go back to what the newer words and the app's own rule make
    /// them. Appended; one already taken back is left as it is.
    @discardableResult public func retractRecallMoveJoin(chainID: UUID) throws -> RecallMoveJoin {
        try appendMoveJoinRevision(chainID: chainID) { latest in latest.isRetracted ? nil : latest.revision(supersedes: latest.id, retracted: true) }
    }

    /// Puts a join or cut taken back in force again, as the newest word over its span.
    @discardableResult public func restoreRecallMoveJoin(chainID: UUID) throws -> RecallMoveJoin {
        try appendMoveJoinRevision(chainID: chainID) { latest in latest.isRetracted ? latest.revision(supersedes: latest.id, retracted: false) : nil }
    }

    private func appendMoveJoinRevision(chainID: UUID, _ make: (RecallMoveJoin) -> RecallMoveJoin?) throws -> RecallMoveJoin {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let all = try database.entities(RecallMoveJoin.entityKind, as: RecallMoveJoin.self)
            guard let latest = all.last(where: { $0.chainID == chainID }) else {
                throw LibraryError.temporal(String(localized: "합치거나 나눈 이동을 찾을 수 없습니다."))
            }
            guard let value = make(latest) else { try database.execute("COMMIT"); return latest }
            try database.insert(value, id: value.id, kind: RecallMoveJoin.entityKind)
            try Task.checkCancellation(); try database.execute("COMMIT")
            return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private static func moveJoinPhotoTimes(_ workspace: TripWorkspace) -> [UUID: Date] {
        Dictionary(workspace.photos.compactMap { photo in photo.time.map { (photo.photoID, $0) } }, uniquingKeysWith: { first, _ in first })
    }
}
