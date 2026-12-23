import Foundation

/// One end of a move's line in the itinerary: where it leaves from (출발) or arrives (도착).
public enum RecallHopEnd: Equatable, Sendable {
    case start, end

    /// "출발 위치", "도착 위치".
    public var noun: String { self == .start ? String(localized: "출발 위치") : String(localized: "도착 위치") }
    /// The ⌘Z step and the right-click item that change this end.
    public var actionName: String { self == .start ? String(localized: "출발 위치 바꾸기") : String(localized: "도착 위치 바꾸기") }
    /// Said in the row while one click on the day map is armed to place this end.
    public var placingHint: String {
        self == .start ? String(localized: "지도를 클릭해 출발 위치를 정하세요 · Esc: 그만두기")
            : String(localized: "지도를 클릭해 도착 위치를 정하세요 · Esc: 그만두기")
    }
    /// Whether a move's header shows its two ends as names of their own: when its words are the two
    /// places (not a ride's line and stops, nor a stay "X 안에서"), and always while one end is being
    /// changed, so the field or the map hint has its place.
    public static func showsEnds(from: String?, to: String?, wordsArePlaces: Bool, changing: Bool) -> Bool {
        changing || (wordsArePlaces && (from == nil || from != to))
    }
    /// The name's tooltip in the move's header, worded as a place block's name's is.
    public var help: String { String(localized: "\(String(describing: noun)) · 클릭: 지도에서 보기 · 두 번 클릭 또는 Return: 위치 바꾸기") }

    /// The photo at this end of a move, of its two (`RecallHopEndTarget.endPhotos`).
    public func photo(of ends: (start: UUID?, end: UUID?)) -> UUID? { self == .start ? ends.start : ends.end }
}

/// What changing one end of a move works on, read when the owner starts the change: the photo standing
/// at that end (the one a drawing of the move starts or ends at), where it stands, and the move's time
/// at that end. Kept apart from the views so the choice it makes can be tested.
public struct RecallHopEndTarget: Equatable, Sendable {
    /// The move's row in the itinerary (`RecallHop.rowKey` with its day), which shows the field.
    public let rowKey: String
    public let end: RecallHopEnd
    /// The photo at this end; nil when no photo with a place stands there on the move's day (a move to
    /// 장소 미확인, the day's last move, one from or to another day).
    public let photoID: UUID?
    /// The place block the header's name for this end is, when it is one of the day's: the 위치 that
    /// names it, else where one would (at its start, where its first photo is). Nil for 장소 미확인,
    /// 전날 or 다음 날, and a group that is no place block.
    public var block: Block? = nil
    /// Where that photo stands now.
    public let coordinate: GeoCoordinate?
    /// Where the other end stands, to search around when this one stands nowhere.
    public let otherCoordinate: GeoCoordinate?
    /// The move's time at this end: where a 위치 goes when no photo stands there.
    public let time: Date
    /// The name the header shows for this end.
    public let name: String?

    /// A place block the end's name is: what a name typed for the end writes, the same record as the
    /// block header's 이름 바꾸기 (`RecallItineraryBlocks.namesBlock`).
    public struct Block: Equatable, Sendable {
        /// The 위치 that names the block now.
        public let namerID: UUID?
        /// The block's start and where its first photo stands: where a 위치 naming it goes.
        public let start: Date
        public let coordinate: GeoCoordinate?
        public init(namerID: UUID?, start: Date, coordinate: GeoCoordinate?) { self.namerID = namerID; self.start = start; self.coordinate = coordinate }
    }

    /// The two photos a move's ends change, read from the groups its header names: the last photo with
    /// a place of the group it leaves, and the first of the group it reaches (each in capture order).
    /// A side whose header names no group of the day (장소 미확인, 다음 날) has none: a place chosen for it
    /// is a 위치 at the move's time, and no photo of another group is moved for it. A start photo is never
    /// one taken after the move leaves, nor an end photo one taken before it arrives (a move inside one
    /// place reads its two ends from the same block).
    public static func endPhotos(leaving: [UUID]?, arriving: [UUID]?, start: Date, end: Date, time: (UUID) -> Date?,
                          placed: (UUID) -> Bool) -> (start: UUID?, end: UUID?) {
        (leaving?.last { placed($0) && (time($0).map { $0 <= start } ?? true) },
         arriving?.first { placed($0) && (time($0).map { $0 >= end } ?? true) })
    }

    public init(rowKey: String, end: RecallHopEnd, photoID: UUID?, block: Block? = nil, coordinate: GeoCoordinate?, otherCoordinate: GeoCoordinate?, time: Date, name: String?) {
        self.rowKey = rowKey; self.end = end; self.photoID = photoID; self.block = block; self.coordinate = coordinate
        self.otherCoordinate = otherCoordinate; self.time = time; self.name = name
    }

    /// The point the place field searches around: this end, else the other end.
    public var searchPoint: GeoCoordinate? { coordinate ?? otherCoordinate }

    /// What a choice in the field does to the trip.
    public enum Change: Equatable {
        /// The end photo stands at the point under the name (nil: a click on the map, which keeps the
        /// name the owner gave it over a short move), as one step: the route is worked out again.
        case movePhoto(UUID, to: GeoCoordinate, name: String?)
        /// No photo stands at this end: a 위치 at the move's time at this end, so the route ends (or
        /// leaves) there. The photos stay where they are.
        case addStop(at: Date, coordinate: GeoCoordinate, name: String)
        /// A name typed for the end's place block: the block's 위치 takes it (one is put at its start
        /// where none names it yet), as the block header's 이름 바꾸기 does. No photo moves.
        case rename(Block, name: String)
        /// Nothing to change; a typed name stays in its field.
        case none
    }

    /// A place chosen (from the list, or a click on the map): the end photo goes there, or with no end
    /// photo a 위치 stands there at the end's time.
    public func change(choosing coordinate: GeoCoordinate, name: String?) -> Change {
        if let photoID { return .movePhoto(photoID, to: coordinate, name: name) }
        return .addStop(at: time, coordinate: coordinate, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? Self.mapPointName)
    }
    /// A name typed with no place found for it: the end's place block is renamed, where it is; its
    /// photos keep their positions (an estimate stays an estimate). An end that is no place block of the
    /// day is not guessed at: the field stays open.
    public func change(naming text: String) -> Change {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let block, block.namerID != nil || block.coordinate != nil else { return .none }
        return .rename(block, name: name)
    }

    /// A 위치 put by a click on the map, until the place store names it. Saved and compared in Korean;
    /// `TripPlaceStop.title` and the name field show it in the reader's language.
    public static let mapPointName = "지도에서 찍은 자리"
}
