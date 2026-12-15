import Foundation

/// The owner's word on which of a day's moves the itinerary shows as one line: `.join` makes every move
/// wholly inside its span one line (and the photos in that span photos taken on the way), `.apart` keeps
/// the moves that meet inside its span on lines of their own, even where the app would join them as one
/// ride. A span from a photo to the same photo is a single cut there.
///
/// Anchored on two photos of the trip, not on the analysis's moves, so it outlives every re-analysis: its
/// span runs from its start photo's time to its end photo's, as the photos' clocks are now, moved by the
/// offsets kept with it where the owner's span starts or ends between photos, and falls back to the times
/// kept with it for a photo that has left the trip. Kept as an append-only chain of
/// revisions with one `chainID`; taking it back is a revision too. Where two overlap, the newer one wins.
public struct RecallMoveJoin: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case join, apart }

    public let id: UUID
    public let chainID: UUID
    public let tripID: UUID
    public let kind: Kind
    public let startPhotoID: UUID
    public let endPhotoID: UUID
    /// The two photos' times when it was saved.
    public let startTime: Date
    public let endTime: Date
    public let createdAt: Date
    public let supersedesID: UUID?
    public let isRetracted: Bool
    /// A join that also takes in the photos of its span beside its moves (이 사진들을 이동에 넣기): they are
    /// photos taken on the way. Nil or false: it joins the moves in its span and nothing else, wherever its
    /// anchor photos lie.
    public let takesPhotos: Bool?
    /// How far the span the owner chose starts after its start photo and ends after its end photo, in
    /// seconds (negative: before it). A join of two lines that start and end between photos covers those
    /// lines alone, never a move between the photo and the line. Nil: at the photo itself.
    public let startOffset: TimeInterval?
    public let endOffset: TimeInterval?

    public static let entityKind = "recallMoveJoin"

    public init(id: UUID = UUID(), chainID: UUID = UUID(), tripID: UUID, kind: Kind, startPhotoID: UUID, endPhotoID: UUID,
                startTime: Date, endTime: Date, createdAt: Date = Date(), supersedesID: UUID? = nil, isRetracted: Bool = false,
                takesPhotos: Bool? = nil, startOffset: TimeInterval? = nil, endOffset: TimeInterval? = nil) {
        self.id = id; self.chainID = chainID; self.tripID = tripID; self.kind = kind
        self.startPhotoID = startPhotoID; self.endPhotoID = endPhotoID
        self.startTime = startTime; self.endTime = endTime
        self.createdAt = createdAt; self.supersedesID = supersedesID; self.isRetracted = isRetracted
        self.takesPhotos = takesPhotos
        self.startOffset = startOffset; self.endOffset = endOffset
    }

    /// The same word as a new revision of its chain, made now.
    func revision(supersedes previous: UUID?, retracted: Bool) -> RecallMoveJoin {
        RecallMoveJoin(chainID: chainID, tripID: tripID, kind: kind, startPhotoID: startPhotoID, endPhotoID: endPhotoID,
                       startTime: startTime, endTime: endTime, supersedesID: previous, isRetracted: retracted, takesPhotos: takesPhotos,
                       startOffset: startOffset, endOffset: endOffset)
    }

    public func validate() throws {
        func invalid(_ message: String) -> LibraryError { .temporal(String(localized: "이동을 합치거나 나눌 수 없습니다. \(String(describing: message))")) }
        guard startTime.timeIntervalSince1970.isFinite, endTime.timeIntervalSince1970.isFinite, createdAt.timeIntervalSince1970.isFinite,
              (startOffset ?? 0).isFinite, (endOffset ?? 0).isFinite, startTime <= endTime,
              keptSpan.start <= keptSpan.end else { throw invalid(String(localized: "구간의 시각이 올바르지 않습니다.")) }
        guard kind == .apart || keptSpan.start < keptSpan.end else { throw invalid(String(localized: "합칠 구간이 비어 있습니다.")) }
    }

    /// The span as it was saved: the times kept with it, moved by its offsets.
    var keptSpan: (start: Date, end: Date) {
        (startTime.addingTimeInterval(startOffset ?? 0), endTime.addingTimeInterval(endOffset ?? 0))
    }

    /// One word in force, with the span it covers now.
    public struct Active: Equatable, Sendable {
        public let join: RecallMoveJoin
        public let span: DateInterval
        public init(join: RecallMoveJoin, span: DateInterval) { self.join = join; self.span = span }
    }

    /// The words in force, oldest first: the newest revision of each chain that is not taken back, over the
    /// span its photos give now (`photoTimes`, the trip's photos) moved by its offsets, or the span kept with
    /// it where a photo left the trip or the two now read backwards. `history` is in saved order: a chain put back after a
    /// newer word is newer than it.
    public static func active(_ history: [RecallMoveJoin], photoTimes: [UUID: Date]) -> [Active] {
        var latest: [UUID: (order: Int, join: RecallMoveJoin)] = [:]
        for (order, revision) in history.enumerated() { latest[revision.chainID] = (order, revision) }
        return latest.values.sorted { $0.order < $1.order }.map(\.join)
            .filter { !$0.isRetracted && (try? $0.validate()) != nil }
            .map { join in
                var start = (photoTimes[join.startPhotoID] ?? join.startTime).addingTimeInterval(join.startOffset ?? 0)
                var end = (photoTimes[join.endPhotoID] ?? join.endTime).addingTimeInterval(join.endOffset ?? 0)
                if start > end || (join.kind == .join && start == end) { (start, end) = join.keptSpan }
                return Active(join: join, span: DateInterval(start: start, end: end))
            }
    }

    /// A new word from `start` to `end`, anchored on two of `timed` (the trip's photos sorted by time,
    /// `anchors`) with how far `start` and `end` lie from them, so its span is the one asked for. Nil where
    /// no photo can anchor it.
    public static func anchored(tripID: UUID, kind: Kind, timed: [(id: UUID, time: Date)], start: Date, end: Date,
                                takesPhotos: Bool = false) -> RecallMoveJoin? {
        guard let anchors = anchors(timed, start: start, end: end) else { return nil }
        func offset(_ time: Date, from photo: Date) -> TimeInterval? { time == photo ? nil : time.timeIntervalSince(photo) }
        return RecallMoveJoin(tripID: tripID, kind: kind, startPhotoID: anchors.start.id, endPhotoID: anchors.end.id,
                              startTime: anchors.start.time, endTime: anchors.end.time, takesPhotos: kind == .join && takesPhotos ? true : nil,
                              startOffset: offset(start, from: anchors.start.time), endOffset: offset(end, from: anchors.end.time))
    }

    /// The two photos a span from `start` to `end` is anchored on, among photos sorted by time: the last at
    /// or before `start` (the first after it, where none is) and the first at or after `end` (the last before
    /// it, where none is); a cut at one time is anchored on one photo at both ends.
    public static func anchors(_ timed: [(id: UUID, time: Date)], start: Date, end: Date) -> (start: (id: UUID, time: Date), end: (id: UUID, time: Date))? {
        guard let first = timed.last(where: { $0.time <= start }) ?? timed.first else { return nil }
        guard start < end else { return (first, first) }
        guard let last = timed.first(where: { $0.time >= end }) ?? timed.last, last.time > first.time else { return nil }
        return (first, last)
    }
}
